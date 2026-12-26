//! End-to-end encrypted contact and pin sync stored in Matrix global account
//! data (`dev.petalnet.loom.contacts.v1`).
//!
//! Verified devices derive the book's key with HKDF-SHA256 from their private
//! `m.cross_signing.self_signing` seed (persisted in the SDK's crypto store
//! after either recovery-key unlock or SAS device verification), and seal
//! each value with XChaCha20-Poly1305 bound to its name and key ID. This
//! keeps contacts and pins synced across restarts and SAS-verified devices
//! without ever persisting a 4S recovery key in UI preferences.
//!
//! Two older forms stay readable and are rewritten sealed on the next read:
//! books under the first cross-signing derivation, and books encrypted solely
//! with the 4S recovery key once unlocked via `recover()` /
//! `unlock_contacts()`. After a cross-signing reset nobody can read a book
//! sealed under the old identity, so a device holding the identity the
//! server publishes replaces it.
use super::{LoomClient, SdkResult};
use anyhow::{Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD_NO_PAD};
use chacha20poly1305::{
    KeyInit, XChaCha20Poly1305, XNonce,
    aead::{Aead, Payload},
};
use hkdf::Hkdf;
use matrix_sdk::{
    encryption::secret_storage::SecretStore,
    ruma::{
        TransactionId,
        events::{
            GlobalAccountDataEventType,
            secret::request::SecretName,
            secret_storage::{
                key::{
                    SecretStorageEncryptionAlgorithm, SecretStorageKeyEventContent,
                    SecretStorageV1AesHmacSha2Properties,
                },
                secret::SecretEventContent,
            },
        },
        serde::Raw,
    },
};
use matrix_sdk_base::crypto::secret_storage::{AesHmacSha2EncryptedData, SecretStorageKey};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::sync::Arc;
use zeroize::Zeroizing;

pub(crate) const BOOK: &str = "dev.petalnet.loom.contacts.v1";

// Leave room for the SDK's base64, authentication data and JSON envelope.
// Keep old single-event books readable, including an intentionally empty book.
const CHUNK: usize = 32 * 1024;
const MAX_BYTES: usize = 32 * 1024 * 1024;
const MAX_PARTS: usize = MAX_BYTES / (CHUNK - 3) + 1;
const MANIFEST: &str = "loom-contacts-chunks-v2\n";
const WRITER: &[u8] = b"dev.petalnet.loom.contact-writer.v2";
const SSK_KEY_ID_PREFIX: &str = "loom.ssk.";
const SSK_KEY_ID_DOMAIN: &[u8] = b"dev.petalnet.loom.contacts.key_id.v1\0";
const SSK_KEY_DOMAIN: &[u8] = b"dev.petalnet.loom.contacts.key.v1\0";
const MATRIX_KEY_PREFIX: [u8; 2] = [0x8b, 0x01];
const BOOK_KEY_ID_PREFIX: &str = "loom.book.";
const BOOK_KEY_SALT: &[u8] = b"dev.petalnet.loom.contacts";
const BOOK_KEY_INFO: &[u8] = b"contact book key v2";
/// The UI asks for the recovery key on this message.
const LOCKED: &str = "Unlock contact sync with recovery";

// One main/background writer at a time inside a process. Other devices use
// independent opaque slots, so staging can never overwrite their active data.
static WRITE_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[derive(Serialize, Deserialize)]
struct Manifest {
    writer: String,
    generation: String,
    bank: u8,
    bytes: usize,
    parts: usize,
}

fn opaque(id: &str) -> bool {
    (1..=64).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

impl Manifest {
    fn parse(head: &str) -> Result<Option<Self>> {
        ensure!(head.len() <= MAX_BYTES, "Contact book too large");
        let Some(raw) = head.strip_prefix(MANIFEST) else {
            ensure!(head.trim_start().starts_with('{'), "Invalid contact book");
            return Ok(None);
        };
        ensure!(raw.len() <= 512, "Invalid contact manifest");
        let m: Self =
            serde_json::from_str(raw).map_err(|_| anyhow::anyhow!("Invalid contact manifest"))?;
        ensure!(
            opaque(&m.writer)
                && opaque(&m.generation)
                && m.bank < 2
                && (CHUNK + 1..=MAX_BYTES).contains(&m.bytes)
                && (2..=MAX_PARTS).contains(&m.parts)
                && m.parts * CHUNK >= m.bytes
                && (m.parts - 1) * (CHUNK - 3) < m.bytes,
            "Invalid contact manifest"
        );
        Ok(Some(m))
    }

    fn stage(data: &str, writer: String, previous: Option<&Self>) -> Result<Self> {
        ensure!(
            opaque(&writer) && data.len() <= MAX_BYTES,
            "Invalid contact upload"
        );
        let bank = previous
            .filter(|p| p.writer == writer)
            .map_or(0, |p| 1 - p.bank);
        Ok(Self {
            writer,
            generation: TransactionId::new().to_string(),
            bank,
            bytes: data.len(),
            parts: chunks(data).count(),
        })
    }

    fn head(&self) -> Result<String> {
        Ok(format!("{MANIFEST}{}", serde_json::to_string(self)?))
    }

    fn name(&self, index: usize) -> String {
        // These keys are visible to the homeserver. No handles, device IDs,
        // contact IDs, profile names or hashes of contact data belong here.
        format!("{BOOK}.chunk.{}.{}.{index}", self.writer, self.bank)
    }

    fn encode(&self, index: usize, part: &str) -> String {
        format!("{}:{index}\n{part}", self.generation)
    }

    fn append(&self, output: &mut String, index: usize, value: &str) -> Result<()> {
        let prefix = format!("{}:{index}\n", self.generation);
        let part = value
            .strip_prefix(&prefix)
            .ok_or_else(|| anyhow::anyhow!("Contact snapshot changed"))?;
        ensure!(
            (1..=CHUNK).contains(&part.len())
                && output.len() + part.len() <= self.bytes
                && (index + 1 == self.parts || part.len() >= CHUNK - 3),
            "Invalid contact chunk"
        );
        output.push_str(part);
        Ok(())
    }
}

// SecretStore accepts UTF-8. Split at character boundaries without base64
// encoding the already-encoded photos a second time.
fn chunks(mut data: &str) -> impl Iterator<Item = &str> {
    std::iter::from_fn(move || {
        if data.is_empty() {
            return None;
        }
        let (next, rest) = data.split_at(data.floor_char_boundary(CHUNK));
        data = rest;
        Some(next)
    })
}

/// The first derivation of the book's key, kept to read books written with
/// it: a hash of the self-signing seed shaped as a 4S key.
fn derive_cross_signing_key(public_key: &str, private_seed: &str) -> Result<SecretStorageKey> {
    let mut id_hasher = Sha256::new();
    id_hasher.update(SSK_KEY_ID_DOMAIN);
    id_hasher.update(public_key.as_bytes());
    let id_digest = id_hasher.finalize();
    let mut key_id = String::with_capacity(SSK_KEY_ID_PREFIX.len() + 32);
    key_id.push_str(SSK_KEY_ID_PREFIX);
    for byte in &id_digest[..16] {
        use std::fmt::Write;
        let _ = write!(&mut key_id, "{byte:02x}");
    }

    let mut key_hasher = Sha256::new();
    key_hasher.update(SSK_KEY_DOMAIN);
    key_hasher.update(private_seed.as_bytes());
    let key_digest = Zeroizing::new(key_hasher.finalize());

    let mut raw = Zeroizing::new([0u8; 35]);
    raw[0..2].copy_from_slice(&MATRIX_KEY_PREFIX);
    raw[2..34].copy_from_slice(&key_digest[..32]);
    raw[34] = raw[..34].iter().fold(0u8, |acc, &b| acc ^ b);

    let encoded = Zeroizing::new(
        bs58::encode(&raw[..])
            .with_alphabet(bs58::Alphabet::BITCOIN)
            .into_string(),
    );
    let info = SecretStorageKeyEventContent::new(
        key_id,
        SecretStorageEncryptionAlgorithm::V1AesHmacSha2(SecretStorageV1AesHmacSha2Properties::new(
            None, None,
        )),
    );
    SecretStorageKey::from_account_data(&encoded, info)
        .map_err(|e| anyhow::anyhow!("Derived contacts key failed: {e}"))
}

fn decrypt_with_key(
    content: &SecretEventContent,
    key: &SecretStorageKey,
    secret_name: &str,
) -> Result<Option<String>> {
    let Some(raw) = content.encrypted.get(key.key_id()) else {
        return Ok(None);
    };
    let encrypted: AesHmacSha2EncryptedData = raw
        .deserialize_as()
        .map_err(|_| anyhow::anyhow!("Invalid encrypted contact payload"))?;
    let name = SecretName::from(secret_name);
    let decrypted = key
        .decrypt(&encrypted, &name)
        .map_err(|_| anyhow::anyhow!("Contact decryption failed"))?;
    let plaintext =
        String::from_utf8(decrypted).map_err(|_| anyhow::anyhow!("Invalid UTF-8 contact data"))?;
    Ok(Some(plaintext))
}

/// The book's key, derived from the self-signing seed that every verified
/// device holds. Its ID names the self-signing public key, so a book from a
/// replaced identity is recognisable without its key.
pub(crate) struct BookKey {
    cipher: XChaCha20Poly1305,
    pub(crate) key_id: String,
}

/// One sealed account data value. The homeserver sees its name, key ID and
/// length; the name and key ID are authenticated.
#[derive(Serialize, Deserialize)]
pub(crate) struct Sealed {
    pub(crate) key_id: String,
    nonce: String,
    ciphertext: String,
}

/// Binds a sealed value to its name and key, so the server cannot swap
/// chunks or replay a value under another name.
fn aad(name: &str, key_id: &str) -> Vec<u8> {
    format!("{name}\n{key_id}").into_bytes()
}

fn book_key_id(public_key: &str) -> String {
    let digest = Sha256::new()
        .chain_update(BOOK_KEY_ID_PREFIX.as_bytes())
        .chain_update(public_key.as_bytes())
        .finalize();
    let mut id = BOOK_KEY_ID_PREFIX.to_owned();
    for byte in &digest[..16] {
        use std::fmt::Write;
        let _ = write!(&mut id, "{byte:02x}");
    }
    id
}

impl BookKey {
    pub(crate) fn derive(public_key: &str, seed: &str) -> Result<Self> {
        let seed = Zeroizing::new(
            STANDARD_NO_PAD
                .decode(seed.trim_end_matches('='))
                .map_err(|_| anyhow::anyhow!("Invalid self-signing seed"))?,
        );
        let mut key = Zeroizing::new([0u8; 32]);
        Hkdf::<Sha256>::new(Some(BOOK_KEY_SALT), &seed)
            .expand(BOOK_KEY_INFO, &mut *key)
            .map_err(|_| anyhow::anyhow!("Contact key derivation failed"))?;
        Ok(Self {
            cipher: XChaCha20Poly1305::new(&(*key).into()),
            key_id: book_key_id(public_key),
        })
    }

    pub(crate) fn seal(&self, name: &str, value: &str) -> Result<Sealed> {
        let mut nonce = [0u8; 24];
        rand::thread_rng().fill_bytes(&mut nonce);
        let ciphertext = self
            .cipher
            .encrypt(
                &XNonce::from(nonce),
                Payload {
                    msg: value.as_bytes(),
                    aad: &aad(name, &self.key_id),
                },
            )
            .map_err(|_| anyhow::anyhow!("Contact encryption failed"))?;
        Ok(Sealed {
            key_id: self.key_id.clone(),
            nonce: STANDARD_NO_PAD.encode(nonce),
            ciphertext: STANDARD_NO_PAD.encode(ciphertext),
        })
    }

    pub(crate) fn open(&self, name: &str, sealed: &Sealed) -> Result<String> {
        ensure!(sealed.key_id == self.key_id, "Contact store key changed");
        let nonce: [u8; 24] = STANDARD_NO_PAD
            .decode(&sealed.nonce)?
            .try_into()
            .map_err(|_| anyhow::anyhow!("Invalid contact nonce"))?;
        let plain = self
            .cipher
            .decrypt(
                &XNonce::from(nonce),
                Payload {
                    msg: &STANDARD_NO_PAD.decode(&sealed.ciphertext)?,
                    aad: &aad(name, &sealed.key_id),
                },
            )
            .map_err(|_| anyhow::anyhow!("Contact decryption failed"))?;
        String::from_utf8(plain).map_err(|_| anyhow::anyhow!("Invalid UTF-8 contact data"))
    }
}

/// Both keys a verified device derives from its identity: the current one
/// and the first derivation, to read and rewrite books it sealed.
pub(crate) struct DerivedKeys {
    pub(crate) book: BookKey,
    first: SecretStorageKey,
}

enum ContactCipher<'a> {
    Book(&'a BookKey),
    Derived(&'a SecretStorageKey),
    Legacy(&'a SecretStore),
}

impl ContactCipher<'_> {
    fn key_id(&self) -> String {
        match self {
            Self::Book(k) => k.key_id.clone(),
            Self::Derived(k) => k.key_id().to_owned(),
            Self::Legacy(_) => "legacy-4s".to_owned(),
        }
    }
}

enum HeadState {
    Empty,
    Book(String),
    Derived(String),
    Legacy(String),
}

impl HeadState {
    fn into_text(self) -> Option<String> {
        match self {
            Self::Empty => None,
            Self::Book(s) | Self::Derived(s) | Self::Legacy(s) => Some(s),
        }
    }
}

impl LoomClient {
    pub async fn unlock_contacts(&self, key: &str) -> Result<()> {
        let store = self
            .client
            .encryption()
            .secret_storage()
            .open_secret_store(&key.trim().replace('-', " "))
            .await
            .sdk()?;
        *self.contact_store.lock().unwrap() = Some(Arc::new(store));
        self.notify_contacts_changed();
        Ok(())
    }

    pub(crate) async fn derived_contact_key(&self) -> Result<Option<DerivedKeys>> {
        let Some((public_key, seed)) = self.self_signing_key().await? else {
            return Ok(None);
        };
        Ok(Some(DerivedKeys {
            book: BookKey::derive(&public_key, &seed)?,
            first: derive_cross_signing_key(&public_key, &seed)?,
        }))
    }

    /// This account's self-signing key, public and private, both in base64;
    /// None on a device that hasn't been verified.
    pub(crate) async fn self_signing_key(&self) -> Result<Option<(String, Zeroizing<String>)>> {
        let Some(crypto) = &self.crypto_store else {
            return Ok(None);
        };
        let Some(identity) = crypto.load_identity().await.sdk()? else {
            return Ok(None);
        };
        let Some(public_key) = identity
            .self_signing_public_key()
            .await
            .and_then(|k| k.get_first_key())
            .map(|k| k.to_base64())
        else {
            return Ok(None);
        };
        let Some(seed) = identity
            .export_secret(&SecretName::CrossSigningSelfSigningKey)
            .await
        else {
            return Ok(None);
        };
        Ok(Some((public_key, Zeroizing::new(seed))))
    }

    async fn contact_keys(&self) -> Result<(Option<DerivedKeys>, Option<Arc<SecretStore>>)> {
        ensure!(
            self.e2ee_status().await?.device_verified,
            "Device verification required"
        );
        let derived = self.derived_contact_key().await?;
        let legacy = self.contact_store.lock().unwrap().clone();
        ensure!(derived.is_some() || legacy.is_some(), LOCKED);
        Ok((derived, legacy))
    }

    async fn get_secret_with_cipher(
        &self,
        cipher: &ContactCipher<'_>,
        secret_name: &str,
    ) -> Result<Option<String>> {
        match cipher {
            ContactCipher::Book(key) => {
                let Some(raw) = self
                    .client
                    .account()
                    .fetch_account_data(secret_name.into())
                    .await
                    .sdk()?
                else {
                    return Ok(None);
                };
                let sealed: Sealed = raw
                    .deserialize_as_unchecked()
                    .map_err(|_| anyhow::anyhow!("Invalid sealed contact event"))?;
                key.open(secret_name, &sealed).map(Some)
            }
            ContactCipher::Derived(key) => {
                let event_type = GlobalAccountDataEventType::from(SecretName::from(secret_name));
                let Some(raw) = self
                    .client
                    .account()
                    .fetch_account_data(event_type)
                    .await
                    .sdk()?
                else {
                    return Ok(None);
                };
                let content = raw
                    .deserialize_as_unchecked::<SecretEventContent>()
                    .map_err(|_| anyhow::anyhow!("Invalid encrypted contact event"))?;
                decrypt_with_key(&content, key, secret_name)
            }
            ContactCipher::Legacy(store) => Ok(store.get_secret(secret_name).await.sdk()?),
        }
    }

    async fn put_secret_with_cipher(
        &self,
        cipher: &ContactCipher<'_>,
        secret_name: &str,
        value: &str,
    ) -> Result<()> {
        match cipher {
            ContactCipher::Book(key) => {
                let raw = Raw::from_json(serde_json::value::to_raw_value(
                    &key.seal(secret_name, value)?,
                )?);
                self.client
                    .account()
                    .set_account_data_raw(secret_name.into(), raw)
                    .await
                    .sdk()?;
                Ok(())
            }
            ContactCipher::Derived(key) => {
                let name = SecretName::from(secret_name);
                let event_type = GlobalAccountDataEventType::from(name.clone());
                let encrypted = key.encrypt(value.as_bytes().to_vec(), &name);
                let mut content = SecretEventContent::new(Default::default());
                content.encrypted.insert(
                    key.key_id().to_owned(),
                    Raw::new(&encrypted)
                        .map_err(|e| anyhow::anyhow!("Encode encrypted contact failed: {e}"))?
                        .cast(),
                );
                let raw = Raw::from_json(serde_json::value::to_raw_value(&content)?);
                self.client
                    .account()
                    .set_account_data_raw(event_type, raw)
                    .await
                    .sdk()?;
                Ok(())
            }
            ContactCipher::Legacy(store) => {
                store.put_secret(secret_name, value).await.sdk()?;
                Ok(())
            }
        }
    }

    async fn read_contact_head(
        &self,
        derived: Option<&DerivedKeys>,
        legacy: Option<&SecretStore>,
    ) -> Result<HeadState> {
        let Some(raw) = self
            .client
            .account()
            .fetch_account_data(BOOK.into())
            .await
            .sdk()?
        else {
            return Ok(HeadState::Empty);
        };
        let value: serde_json::Value = raw
            .deserialize_as_unchecked()
            .map_err(|_| anyhow::anyhow!("Invalid contact book"))?;
        // Deleted account data comes back as an empty object.
        if value.as_object().is_some_and(|o| o.is_empty()) {
            return Ok(HeadState::Empty);
        }
        if value.get("ciphertext").is_some() {
            let sealed: Sealed = serde_json::from_value(value)
                .map_err(|_| anyhow::anyhow!("Invalid contact book"))?;
            let Some(keys) = derived else { bail!(LOCKED) };
            if sealed.key_id == keys.book.key_id {
                return keys.book.open(BOOK, &sealed).map(HeadState::Book);
            }
            return self.replaced_book().await;
        }
        let content: SecretEventContent =
            serde_json::from_value(value).map_err(|_| anyhow::anyhow!("Invalid contact book"))?;
        if content.encrypted.is_empty() {
            return Ok(HeadState::Empty);
        }
        if let Some(keys) = derived
            && let Some(head) = decrypt_with_key(&content, &keys.first, BOOK)?
        {
            return Ok(HeadState::Derived(head));
        }
        if let Some(store) = legacy
            && let Some(head) = store.get_secret(BOOK).await.sdk()?
        {
            return Ok(HeadState::Legacy(head));
        }
        // An event encrypted under another key is never an empty book. If it
        // holds a legacy 4S ciphertext and 4S hasn't been unlocked yet, ask for
        // the recovery key once so we can decrypt and migrate it.
        if legacy.is_none()
            && content
                .encrypted
                .keys()
                .any(|k| !k.starts_with(SSK_KEY_ID_PREFIX))
        {
            bail!(LOCKED);
        }
        self.replaced_book().await
    }

    /// A book sealed under another cross-signing identity. After a reset no
    /// device can read it, so a device holding the identity the server
    /// publishes treats it as empty and the next write replaces it. A device
    /// still holding an older identity must not overwrite a newer book.
    async fn replaced_book(&self) -> Result<HeadState> {
        ensure!(
            self.identity_is_published().await?,
            "Contact store key changed"
        );
        Ok(HeadState::Empty)
    }

    /// Whether this device's cross-signing identity is the one the server
    /// publishes now, asked of the server.
    pub async fn identity_is_published(&self) -> Result<bool> {
        let crypto = self
            .crypto_store
            .as_ref()
            .ok_or_else(|| anyhow::anyhow!("Contact store key changed"))?;
        let mine = match crypto.load_identity().await.sdk()? {
            Some(identity) => identity
                .master_public_key()
                .await
                .and_then(|k| k.get_first_key()),
            None => None,
        };
        let user = self
            .client
            .user_id()
            .ok_or_else(|| anyhow::anyhow!("Not signed in"))?
            .to_owned();
        let published = self
            .client
            .encryption()
            .request_user_identity(&user)
            .await
            .sdk()?
            .and_then(|identity| identity.master_key().get_first_key());
        Ok(mine.is_some() && mine == published)
    }

    async fn read_chunks(&self, cipher: &ContactCipher<'_>, m: &Manifest) -> Result<String> {
        let mut data = String::with_capacity(m.bytes);
        for index in 0..m.parts {
            let value = self
                .get_secret_with_cipher(cipher, &m.name(index))
                .await?
                .ok_or_else(|| anyhow::anyhow!("Missing contact chunk"))?;
            m.append(&mut data, index, &value)?;
        }
        ensure!(data.len() == m.bytes, "Incomplete contact snapshot");
        Ok(data)
    }

    async fn write_contacts_locked(
        &self,
        data: &str,
        derived: Option<&DerivedKeys>,
        legacy: Option<&SecretStore>,
    ) -> Result<()> {
        let cipher = match (derived, legacy) {
            (Some(keys), _) => ContactCipher::Book(&keys.book),
            (None, Some(store)) => ContactCipher::Legacy(store),
            (None, None) => bail!(LOCKED),
        };
        let previous = self.read_contact_head(derived, legacy).await?.into_text();
        let old = previous
            .as_deref()
            .map(Manifest::parse)
            .transpose()?
            .flatten();
        if data.len() <= CHUNK {
            self.put_secret_with_cipher(&cipher, BOOK, data).await?;
            return Ok(());
        }
        let state = self.client.state_store();
        let writer = match state.get_custom_value(WRITER).await.sdk()? {
            Some(bytes) => {
                String::from_utf8(bytes).map_err(|_| anyhow::anyhow!("Invalid contact writer"))?
            }
            None => {
                let id = TransactionId::new().to_string();
                state
                    .set_custom_value_no_read(WRITER, id.as_bytes().to_vec())
                    .await
                    .sdk()?;
                id
            }
        };
        let m = Manifest::stage(data, writer, old.as_ref())?;
        for (index, part) in chunks(data).enumerate() {
            self.put_secret_with_cipher(&cipher, &m.name(index), &m.encode(index, part))
                .await?;
        }
        // Publish the encrypted pointer last. Matrix account data has no CAS,
        // so recheck after a long upload and retry through the normal merge
        // loop if another device has advanced the book in the meantime.
        let (cur_derived, cur_legacy) = self.contact_keys().await?;
        let cur_cipher = match (cur_derived.as_ref(), cur_legacy.as_deref()) {
            (Some(keys), _) => ContactCipher::Book(&keys.book),
            (None, Some(store)) => ContactCipher::Legacy(store),
            (None, None) => bail!(LOCKED),
        };
        let cur_head = self
            .read_contact_head(cur_derived.as_ref(), cur_legacy.as_deref())
            .await?
            .into_text();
        ensure!(
            cur_cipher.key_id() == cipher.key_id() && cur_head == previous,
            "Contact snapshot changed during upload"
        );
        self.put_secret_with_cipher(&cipher, BOOK, &m.head()?)
            .await?;
        Ok(())
    }

    pub async fn read_contacts(&self) -> Result<Option<String>> {
        let (derived, legacy) = self.contact_keys().await?;
        let head = self
            .read_contact_head(derived.as_ref(), legacy.as_deref())
            .await?;
        let missing = || anyhow::anyhow!(LOCKED);
        let (head_text, cipher) = match head {
            HeadState::Empty => return Ok(None),
            HeadState::Book(s) => (
                s,
                ContactCipher::Book(&derived.as_ref().ok_or_else(missing)?.book),
            ),
            HeadState::Derived(s) => (
                s,
                ContactCipher::Derived(&derived.as_ref().ok_or_else(missing)?.first),
            ),
            HeadState::Legacy(s) => (
                s,
                ContactCipher::Legacy(legacy.as_deref().ok_or_else(missing)?),
            ),
        };
        let data = match Manifest::parse(&head_text)? {
            None => head_text,
            Some(m) => self.read_chunks(&cipher, &m).await?,
        };
        // Rewrite older books sealed, so SAS-verified devices read them too.
        if !matches!(cipher, ContactCipher::Book(_))
            && let Some(keys) = derived.as_ref()
        {
            let _guard = WRITE_LOCK.lock().await;
            let _ = self
                .write_contacts_locked(&data, Some(keys), legacy.as_deref())
                .await;
        }
        Ok(Some(data))
    }

    pub async fn write_contacts(&self, data: &str) -> Result<()> {
        ensure!(
            data.len() <= MAX_BYTES && data.trim_start().starts_with('{'),
            "Invalid or oversized contact book"
        );
        let _guard = WRITE_LOCK.lock().await;
        let (derived, legacy) = self.contact_keys().await?;
        self.write_contacts_locked(data, derived.as_ref(), legacy.as_deref())
            .await
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[test]
    fn utf8_and_large_photo_round_trip_without_identity_in_names() {
        let data = format!("{}🌍{}", "x".repeat(CHUNK - 1), "a".repeat(CHUNK * 3));
        let m = Manifest::stage(&data, "opaque".into(), None).unwrap();
        let parsed = Manifest::parse(&m.head().unwrap()).unwrap().unwrap();
        let mut out = String::new();
        for (i, part) in chunks(&data).enumerate() {
            assert_eq!(m.name(i), format!("{BOOK}.chunk.opaque.0.{i}"));
            parsed.append(&mut out, i, &m.encode(i, part)).unwrap();
        }
        assert_eq!(out, data);
        assert_eq!(parsed.parts, 5);
        assert!(
            Manifest::parse(r#"{"version":1,"fields":{}}"#)
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn failed_staging_preserves_published_chunks_and_retries_reject_stale_parts() {
        let data = "x".repeat(CHUNK + 17);
        let old = Manifest::stage(&data, "one".into(), None).unwrap();
        let attempt = Manifest::stage(&data, "one".into(), Some(&old)).unwrap();
        let retry = Manifest::stage(&data, "one".into(), Some(&old)).unwrap();
        let peer = Manifest::stage(&data, "two".into(), Some(&old)).unwrap();
        for (i, part) in chunks(&data).enumerate() {
            assert_ne!(attempt.name(i), old.name(i));
            assert_ne!(peer.name(i), attempt.name(i));
            assert_eq!(retry.name(i), attempt.name(i));
            assert!(
                retry
                    .append(&mut String::new(), i, &attempt.encode(i, part))
                    .is_err()
            );
            assert!(
                retry
                    .append(&mut String::new(), i, &retry.encode(i + 1, part))
                    .is_err()
            );
        }
    }

    #[test]
    fn refuses_unbounded_or_malformed_manifest_before_allocation() {
        let mut m = Manifest::stage(&"x".repeat(CHUNK + 1), "one".into(), None).unwrap();
        m.parts = usize::MAX;
        assert!(Manifest::parse(&m.head().unwrap()).is_err());
        m.parts = 2;
        m.bytes = MAX_BYTES + 1;
        assert!(Manifest::parse(&m.head().unwrap()).is_err());
        m.bytes = CHUNK + 1;
        m.writer = "bad/name".into();
        assert!(Manifest::parse(&m.head().unwrap()).is_err());
    }

    #[test]
    fn a_sealed_value_opens_only_under_its_name_and_key() {
        let seed = STANDARD_NO_PAD.encode([7u8; 32]);
        let key = BookKey::derive("pub-A", &seed).unwrap();
        let sealed = key.seal(BOOK, r#"{"secret":true}"#).unwrap();
        assert!(sealed.key_id.starts_with(BOOK_KEY_ID_PREFIX));
        // With its quotes, which sealed text has nowhere by chance.
        assert!(!sealed.ciphertext.contains(r#""secret""#));
        let again = BookKey::derive("pub-A", &seed).unwrap();
        assert_eq!(again.open(BOOK, &sealed).unwrap(), r#"{"secret":true}"#);
        // The server swapping a chunk in under another name breaks it.
        assert!(key.open("other.event", &sealed).is_err());
        let other = BookKey::derive("pub-A", &STANDARD_NO_PAD.encode([8u8; 32])).unwrap();
        assert!(other.open(BOOK, &sealed).is_err());
        let mut relabelled = key.seal(BOOK, "x").unwrap();
        relabelled.key_id = book_key_id("pub-B");
        assert!(
            BookKey::derive("pub-B", &seed)
                .unwrap()
                .open(BOOK, &relabelled)
                .is_err()
        );
    }

    #[test]
    fn cross_signing_derived_key_is_deterministic_and_authenticates_payload() {
        let k1 = derive_cross_signing_key("pub-A", "seed-secret-A").unwrap();
        let k2 = derive_cross_signing_key("pub-A", "seed-secret-A").unwrap();
        let other = derive_cross_signing_key("pub-B", "seed-secret-B").unwrap();
        assert!(k1.key_id().starts_with(SSK_KEY_ID_PREFIX));
        assert_eq!(k1.key_id(), k2.key_id());
        assert_ne!(k1.key_id(), other.key_id());

        let name = SecretName::from(BOOK);
        let payload = r#"{"version":1,"fields":{"pin/a":[1,"d",true]}}"#;
        let encrypted = k1.encrypt(payload.as_bytes().to_vec(), &name);
        let mut event = SecretEventContent::new(Default::default());
        event
            .encrypted
            .insert(k1.key_id().to_owned(), Raw::new(&encrypted).unwrap().cast());
        assert_eq!(
            decrypt_with_key(&event, &k2, BOOK).unwrap().as_deref(),
            Some(payload)
        );
        assert_eq!(decrypt_with_key(&event, &other, BOOK).unwrap(), None);
        // Wrong secret name must fail MAC check.
        assert!(decrypt_with_key(&event, &k2, "other.event").is_err());
    }

    #[cfg(not(target_family = "wasm"))]
    pub(crate) mod integration {
        use super::*;
        use matrix_sdk::{
            Client, SessionMeta, SessionTokens, SqliteCryptoStore, SqliteStateStore,
            SqliteStoreConfig,
            authentication::matrix::MatrixSession,
            config::StoreConfig,
            ruma::{device_id, user_id},
            test_utils::mocks::MatrixMockServer,
        };
        use matrix_sdk_base::crypto::store::IntoCryptoStore;
        use matrix_sdk_common::cross_process_lock::CrossProcessLockConfig;
        use std::collections::HashMap;
        use std::sync::Mutex;
        use wiremock::{
            Mock, Request, ResponseTemplate,
            matchers::{method, path_regex},
        };

        type AccountDataMap = Arc<Mutex<HashMap<String, serde_json::Value>>>;

        async fn mount_account_data(server: &MatrixMockServer) -> AccountDataMap {
            Mock::given(method("GET"))
                .and(path_regex(r"^/_matrix/client/versions$"))
                .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "versions": ["v1.12"]
                })))
                .mount(server.server())
                .await;

            let store: AccountDataMap = Default::default();
            let get_store = store.clone();
            Mock::given(method("GET"))
                .and(path_regex(
                    r"^/_matrix/client/v3/user/[^/]+/account_data/.+$",
                ))
                .respond_with(move |req: &Request| {
                    let key = req
                        .url
                        .path()
                        .rsplit_once("/account_data/")
                        .map(|(_, k)| k.to_owned())
                        .unwrap_or_default();
                    match get_store.lock().unwrap().get(&key) {
                        Some(v) => ResponseTemplate::new(200).set_body_json(v),
                        None => ResponseTemplate::new(404).set_body_json(serde_json::json!({
                            "errcode": "M_NOT_FOUND",
                            "error": "Account data not found"
                        })),
                    }
                })
                .mount(server.server())
                .await;

            let put_store = store.clone();
            Mock::given(method("PUT"))
                .and(path_regex(
                    r"^/_matrix/client/v3/user/[^/]+/account_data/.+$",
                ))
                .respond_with(move |req: &Request| {
                    let key = req
                        .url
                        .path()
                        .rsplit_once("/account_data/")
                        .map(|(_, k)| k.to_owned())
                        .unwrap_or_default();
                    let body: serde_json::Value =
                        serde_json::from_slice(&req.body).unwrap_or_default();
                    put_store.lock().unwrap().insert(key, body);
                    ResponseTemplate::new(200).set_body_json(serde_json::json!({}))
                })
                .mount(server.server())
                .await;

            store
        }

        pub(crate) async fn make_device(
            server: &MatrixMockServer,
            dir: &std::path::Path,
            device: &str,
        ) -> (
            LoomClient,
            Arc<matrix_sdk_base::crypto::store::DynCryptoStore>,
        ) {
            let path = dir.join(device);
            std::fs::create_dir_all(&path).unwrap();
            let cfg = SqliteStoreConfig::new(&path);
            let state = SqliteStateStore::open_with_config(&cfg).await.unwrap();
            let crypto = SqliteCryptoStore::open_with_config(&cfg)
                .await
                .unwrap()
                .into_crypto_store();
            let client = Client::builder()
                .homeserver_url(server.uri())
                .cross_process_store_config(CrossProcessLockConfig::SingleProcess)
                .store_config(
                    StoreConfig::new(CrossProcessLockConfig::SingleProcess)
                        .state_store(state)
                        .crypto_store(crypto.clone()),
                )
                .build()
                .await
                .unwrap();
            client
                .restore_session(MatrixSession {
                    meta: SessionMeta {
                        user_id: user_id!("@petra:loom.test").to_owned(),
                        device_id: device.into(),
                    },
                    tokens: SessionTokens {
                        access_token: format!("tok-{device}"),
                        refresh_token: None,
                    },
                })
                .await
                .unwrap();
            let loom = LoomClient::with_crypto_store(client, path, Some(crypto.clone()));
            (loom, crypto)
        }

        pub(crate) struct TempDir(std::path::PathBuf);
        impl TempDir {
            pub(crate) fn new() -> Self {
                let p = std::env::temp_dir()
                    .join(format!("loom-contacts-test-{}", TransactionId::new()));
                std::fs::create_dir_all(&p).unwrap();
                Self(p)
            }
            pub(crate) fn path(&self) -> &std::path::Path {
                &self.0
            }
        }
        impl Drop for TempDir {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        pub(crate) struct CrossSigningFixture {
            bundle: matrix_sdk_base::crypto::types::SecretsBundle,
            pub(crate) master_pub: serde_json::Value,
            pub(crate) ssk_pub: serde_json::Value,
            pub(crate) usk_pub: serde_json::Value,
        }

        pub(crate) async fn verify_with_cross_signing(
            client: &Client,
            existing: Option<&CrossSigningFixture>,
        ) -> CrossSigningFixture {
            use matrix_sdk_base::crypto::types::requests::AnyIncomingResponse;
            let user = user_id!("@petra:loom.test");
            let dev_id = client.device_id().unwrap();

            // Bootstrap or import cross-signing keys into the persistent CryptoStore.
            let olm_guard = client.olm_machine_for_testing().await;
            let olm = olm_guard.as_ref().unwrap();
            let fixture = match existing {
                None => {
                    let reqs = olm.bootstrap_cross_signing(true).await.unwrap();
                    let exported = olm.store().export_secrets_bundle().await.unwrap();
                    CrossSigningFixture {
                        bundle: exported,
                        master_pub: serde_json::to_value(
                            reqs.upload_signing_keys_req.master_key.unwrap(),
                        )
                        .unwrap(),
                        ssk_pub: serde_json::to_value(
                            reqs.upload_signing_keys_req.self_signing_key.unwrap(),
                        )
                        .unwrap(),
                        usk_pub: serde_json::to_value(
                            reqs.upload_signing_keys_req.user_signing_key.unwrap(),
                        )
                        .unwrap(),
                    }
                }
                Some(f) => {
                    olm.store().import_secrets_bundle(&f.bundle).await.unwrap();
                    CrossSigningFixture {
                        bundle: f.bundle.clone(),
                        master_pub: f.master_pub.clone(),
                        ssk_pub: f.ssk_pub.clone(),
                        usk_pub: f.usk_pub.clone(),
                    }
                }
            };

            let own_device = olm.get_device(user, dev_id, None).await.unwrap().unwrap();
            let mut signed_device_keys = serde_json::to_value(own_device.as_device_keys()).unwrap();
            let sig_req = own_device.verify().await.unwrap();
            let sig_json = serde_json::to_value(&sig_req.signed_keys).unwrap();
            if let Some(new_sigs) = sig_json
                .get(user.as_str())
                .and_then(|u| u.get(dev_id.as_str()))
                .and_then(|d| d.get("signatures"))
                .and_then(|s| s.get(user.as_str()))
                .and_then(|m| m.as_object())
                && let Some(existing_sigs) =
                    signed_device_keys["signatures"][user.as_str()].as_object_mut()
            {
                for (k, v) in new_sigs {
                    existing_sigs.insert(k.clone(), v.clone());
                }
            }

            fn raw_val<T>(v: &serde_json::Value) -> Raw<T> {
                Raw::from_json(serde_json::value::to_raw_value(v).unwrap())
            }
            let mut query_resp = matrix_sdk::ruma::api::client::keys::get_keys::v3::Response::new();
            query_resp.device_keys.insert(
                user.to_owned(),
                [(dev_id.to_owned(), raw_val(&signed_device_keys))]
                    .into_iter()
                    .collect(),
            );
            query_resp
                .master_keys
                .insert(user.to_owned(), raw_val(&fixture.master_pub));
            query_resp
                .self_signing_keys
                .insert(user.to_owned(), raw_val(&fixture.ssk_pub));
            query_resp
                .user_signing_keys
                .insert(user.to_owned(), raw_val(&fixture.usk_pub));

            let (txn_id, _req) = olm.query_keys_for_users([user]);
            olm.mark_request_as_sent(&txn_id, AnyIncomingResponse::KeysQuery(&query_resp))
                .await
                .unwrap();
            drop(olm_guard);

            assert!(
                client
                    .encryption()
                    .get_own_device()
                    .await
                    .unwrap()
                    .unwrap()
                    .is_cross_signed_by_owner(),
                "test device should be cross-signed"
            );
            fixture
        }

        #[tokio::test]
        async fn verified_devices_sync_small_and_chunked_books_without_recovery_key() {
            let server = MatrixMockServer::new().await;
            let account_data = mount_account_data(&server).await;
            let tmp = TempDir::new();

            let (dev_a, _) = make_device(&server, tmp.path(), "PHONE1").await;
            let (dev_b, _) = make_device(&server, tmp.path(), "IPAD2").await;

            // Unverified device must be refused before any read/write.
            let err = dev_a.read_contacts().await.unwrap_err().to_string();
            assert!(err.contains("Device verification required"), "got: {err}");

            // Bootstrap cross-signing on Phone, gossip bundle to iPad (SAS flow).
            let fixture = verify_with_cross_signing(dev_a.client(), None).await;
            verify_with_cross_signing(dev_b.client(), Some(&fixture)).await;

            // Neither device has ever entered a 4S recovery key (`contact_store` is None).
            assert_eq!(dev_a.read_contacts().await.unwrap(), None);

            // Small single-event pin book written by Phone -> read by iPad.
            let small =
                r#"{"version":1,"fields":{"imported":[1,"a",true],"pin/alice":[2,"a",true]}}"#;
            dev_a.write_contacts(small).await.unwrap();
            assert_eq!(dev_b.read_contacts().await.unwrap().as_deref(), Some(small));

            // Ensure plaintext never appears in account data on the homeserver.
            let stored = account_data.lock().unwrap().get(BOOK).unwrap().to_string();
            assert!(!stored.contains("pin/alice"));

            // Simulate app restart on Phone: fresh LoomClient over the same SQLite dir,
            // with `contact_store = None`. It still reads & writes automatically!
            let (dev_a_restarted, _) = make_device(&server, tmp.path(), "PHONE1").await;
            assert_eq!(
                dev_a_restarted.read_contacts().await.unwrap().as_deref(),
                Some(small)
            );

            // Large chunked book (> 32 KiB) written by restarted Phone -> read by iPad.
            let large = format!(
                r#"{{"version":1,"fields":{{"imported":[1,"a",true],"photo/alice":[2,"a","{}"]}}}}"#,
                "B".repeat(CHUNK + 4096)
            );
            dev_a_restarted.write_contacts(&large).await.unwrap();
            assert_eq!(
                dev_b.read_contacts().await.unwrap().as_deref(),
                Some(large.as_str())
            );
        }

        #[tokio::test]
        async fn a_book_under_the_first_derivation_is_read_and_resealed() {
            let server = MatrixMockServer::new().await;
            let account_data = mount_account_data(&server).await;
            let tmp = TempDir::new();
            let (dev_a, _) = make_device(&server, tmp.path(), "PHONE1").await;
            let (dev_b, _) = make_device(&server, tmp.path(), "IPAD2").await;
            let fixture = verify_with_cross_signing(dev_a.client(), None).await;
            verify_with_cross_signing(dev_b.client(), Some(&fixture)).await;
            let keys = dev_a.derived_contact_key().await.unwrap().unwrap();
            let book = r#"{"version":1,"fields":{"pin/alice":[2,"a",true]}}"#;
            dev_a
                .put_secret_with_cipher(&ContactCipher::Derived(&keys.first), BOOK, book)
                .await
                .unwrap();
            assert_eq!(dev_b.read_contacts().await.unwrap().as_deref(), Some(book));
            let stored = account_data.lock().unwrap().get(BOOK).unwrap().clone();
            assert_eq!(stored["key_id"], keys.book.key_id.as_str());
            assert_eq!(dev_a.read_contacts().await.unwrap().as_deref(), Some(book));
        }

        #[tokio::test]
        async fn after_a_cross_signing_reset_only_the_new_identity_replaces_the_book() {
            let server = MatrixMockServer::new().await;
            mount_account_data(&server).await;
            let tmp = TempDir::new();
            let (old, _) = make_device(&server, tmp.path(), "PHONE1").await;
            verify_with_cross_signing(old.client(), None).await;
            old.write_contacts(r#"{"version":1,"fields":{}}"#)
                .await
                .unwrap();

            // A reset: a new identity, which the server now publishes.
            let (new, _) = make_device(&server, tmp.path(), "LAPTOP3").await;
            let reset = verify_with_cross_signing(new.client(), None).await;
            let user = "@petra:loom.test";
            Mock::given(method("POST"))
                .and(path_regex(r"/keys/query$"))
                .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "device_keys": {},
                    "master_keys": {user: reset.master_pub},
                    "self_signing_keys": {user: reset.ssk_pub},
                    "user_signing_keys": {user: reset.usk_pub},
                })))
                .mount(server.server())
                .await;

            assert_eq!(new.read_contacts().await.unwrap(), None);
            let fresh = r#"{"version":1,"fields":{"pin/b":[3,"c",true]}}"#;
            new.write_contacts(fresh).await.unwrap();
            assert_eq!(new.read_contacts().await.unwrap().as_deref(), Some(fresh));
            // The device on the replaced identity can neither read nor
            // overwrite the new book.
            assert!(old.read_contacts().await.is_err());
            assert!(
                old.write_contacts(r#"{"version":1,"fields":{}}"#)
                    .await
                    .is_err()
            );
            assert_eq!(new.read_contacts().await.unwrap().as_deref(), Some(fresh));
        }

        #[tokio::test]
        async fn legacy_4s_book_prompts_once_then_migrates_for_sas_devices() {
            let server = MatrixMockServer::new().await;
            let account_data = mount_account_data(&server).await;
            let tmp = TempDir::new();

            let (dev_a, _) = make_device(&server, tmp.path(), "PHONE1").await;
            let (dev_b, _) = make_device(&server, tmp.path(), "IPAD2").await;
            let fixture = verify_with_cross_signing(dev_a.client(), None).await;
            verify_with_cross_signing(dev_b.client(), Some(&fixture)).await;

            // Seed a legacy 4S secret storage key + legacy-encrypted contacts book on server.
            let legacy_key = SecretStorageKey::new();
            let recovery_key = legacy_key.to_base58();
            let legacy_key_id = legacy_key.key_id().to_owned();
            let legacy_payload =
                r#"{"version":1,"fields":{"imported":[1,"old",true],"pin/bob":[2,"old",true]}}"#;
            let enc =
                legacy_key.encrypt(legacy_payload.as_bytes().to_vec(), &SecretName::from(BOOK));
            let mut legacy_event = SecretEventContent::new(Default::default());
            legacy_event
                .encrypted
                .insert(legacy_key_id.clone(), Raw::new(&enc).unwrap().cast());
            {
                let mut map = account_data.lock().unwrap();
                map.insert(
                    "m.secret_storage.default_key".to_owned(),
                    serde_json::json!({ "key": legacy_key_id }),
                );
                map.insert(
                    legacy_key.event_type().to_string(),
                    serde_json::to_value(legacy_key.event_content()).unwrap(),
                );
                map.insert(
                    BOOK.to_owned(),
                    serde_json::to_value(&legacy_event).unwrap(),
                );
            }

            // Before recovery key unlock, neither device clobbers the legacy book:
            // both ask to unlock with recovery.
            let err = dev_b.read_contacts().await.unwrap_err().to_string();
            assert!(err.contains("Unlock contact sync"), "got: {err}");

            // Unlocking ONCE on Phone decrypts the legacy book AND migrates it to loom.ssk.*!
            dev_a.unlock_contacts(&recovery_key).await.unwrap();
            assert_eq!(
                dev_a.read_contacts().await.unwrap().as_deref(),
                Some(legacy_payload)
            );

            // Now SAS-verified iPad (which NEVER entered the recovery key) reads it automatically!
            assert_eq!(
                dev_b.read_contacts().await.unwrap().as_deref(),
                Some(legacy_payload)
            );
        }

        #[tokio::test]
        async fn sync_contacts_account_data_notifies_subscribers_immediately() {
            let server = MatrixMockServer::new().await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client, std::env::temp_dir());
            let stop = crate::SubscriptionStop::default();
            let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
            loom.subscribe_contacts_until(stop.clone(), move |v| tx.send(v).is_ok())
                .await
                .unwrap();

            // Mock a /sync response delivering dev.petalnet.loom.contacts.v1 in account_data.
            server.mock_sync().ok_and_run(&loom.client, |_| {}).await;
            let sync_body = serde_json::json!({
                "next_batch": "s2",
                "account_data": {
                    "events": [{
                        "type": BOOK,
                        "content": { "encrypted": {} }
                    }]
                }
            });
            Mock::given(method("GET"))
                .and(path_regex(r"^/_matrix/client/v3/sync"))
                .respond_with(ResponseTemplate::new(200).set_body_json(sync_body))
                .mount(server.server())
                .await;

            loom.start_sync(|_| {}).await.unwrap();
            let ver = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
                .await
                .unwrap()
                .unwrap();
            assert!(ver >= 1);

            stop.cancel();
            loom.stop().await;
            let _ = device_id!("UNUSED");
        }
    }
}
