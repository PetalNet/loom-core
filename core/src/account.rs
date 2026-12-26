//! Matrix profile and session management. Provider logins remain separate.
use crate::{LoomClient, SdkResult, signin};
use anyhow::{Result, ensure};
use matrix_sdk::{
    ruma::{
        OwnedDeviceId,
        api::client::{
            discovery::get_authorization_server_metadata::v1::{
                AccountManagementActionData, DeviceDeleteData,
            },
            uiaa,
        },
    },
    store::{StateStoreDataKey, StateStoreDataValue},
};
use reqwest::Url;
use serde_json::json;

/// How long the server may take to name its account page.
const PORTAL_PATIENCE: std::time::Duration = std::time::Duration::from_secs(10);

/// The one stage left of each way to approve, for the ways with only one.
fn last_stages(info: &uiaa::UiaaInfo) -> impl Iterator<Item = &uiaa::AuthType> {
    info.flows.iter().filter_map(|flow| {
        let mut left = flow.stages.iter().filter(|s| !info.completed.contains(s));
        left.next().filter(|_| left.next().is_none())
    })
}

/// The page where the person approves in the browser what the server will
/// not do without them, and what to send it once they have: the
/// homeserver's own fallback page for `m.login.sso`, or the page it names
/// for `m.oauth`. None when it asks for something else, or its page fails
/// the checks a sign-in's page has to pass ([`signin::check_page`]).
pub(crate) fn browser_approval(
    info: &uiaa::UiaaInfo,
    homeserver: &Url,
) -> Option<(Url, uiaa::AuthData)> {
    last_stages(info).find_map(|stage| {
        let (page, approved) = match stage {
            uiaa::AuthType::Sso => {
                let session = info.session.clone()?;
                let mut page = homeserver.clone();
                page.set_query(None);
                page.set_fragment(None);
                page.path_segments_mut().ok()?.pop_if_empty().extend([
                    "_matrix",
                    "client",
                    "v3",
                    "auth",
                    "m.login.sso",
                    "fallback",
                    "web",
                ]);
                page.query_pairs_mut().append_pair("session", &session);
                (page, uiaa::AuthData::fallback_acknowledgement(session))
            }
            uiaa::AuthType::OAuth => {
                let named: uiaa::OAuthParams = info.params(stage).ok()??;
                let mut approved = uiaa::OAuth::new();
                approved.session = info.session.clone();
                (
                    Url::parse(&named.url).ok()?,
                    uiaa::AuthData::OAuth(approved),
                )
            }
            _ => return None,
        };
        signin::check_page(&page, homeserver).ok()?;
        Some((page, approved))
    })
}

/// What the server asks for before it removes a device: a password or
/// nothing at all where it takes that, else its page in the browser.
fn challenge(info: &uiaa::UiaaInfo, homeserver: &Url) -> String {
    let typed = last_stages(info)
        .find(|stage| matches!(stage, uiaa::AuthType::Password | uiaa::AuthType::Dummy));
    if let Some(stage) = typed {
        return json!({"stage":stage.as_str(),"session":info.session}).to_string();
    }
    match browser_approval(info, homeserver) {
        // `m.oauth` is for new signing keys only.
        Some((page, uiaa::AuthData::FallbackAcknowledgement(_))) => {
            json!({"stage":"m.login.sso","session":info.session,"page":page}).to_string()
        }
        _ => json!({"stage":"unsupported","session":info.session}).to_string(),
    }
}

/// The type of a room or profile photo; PNG and JPEG are the two taken.
pub(crate) fn image_type(bytes: &[u8]) -> Result<mime::Mime> {
    ensure!(
        bytes.len() <= 5 * 1024 * 1024,
        "Maximum avatar size is 5 MiB"
    );
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Ok(mime::IMAGE_PNG)
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Ok(mime::IMAGE_JPEG)
    } else {
        anyhow::bail!("Expected a PNG or JPEG")
    }
}

impl LoomClient {
    pub async fn account_profile(&self) -> Result<String> {
        let account = self.client.account();
        Ok(json!({"name":account.get_display_name().await.sdk()?,
            "device": self.client.device_id(), "server":self.client.homeserver().host_str()})
        .to_string())
    }

    pub async fn update_display_name(&self, name: String) -> Result<()> {
        let name = name.trim();
        ensure!(!name.is_empty(), "Empty profile name");
        self.client
            .account()
            .set_display_name(Some(name))
            .await
            .sdk()
    }

    pub async fn update_avatar(&self, bytes: Vec<u8>) -> Result<()> {
        // Without where it was taken, on what, and any notes in the file.
        let (image_type, bytes) = crate::photo::without_metadata(&bytes)?;
        let account = self.client.account();
        let photo = account.upload_avatar(&image_type, bytes).await.sdk()?;
        // The SDK keeps the photo's address, and learns a new one only by
        // asking for it. That can fail, and would leave the old photo known
        // for good, so it is told here.
        if let Some(me) = self.client.user_id() {
            let _ = self
                .client
                .state_store()
                .set_kv_data(
                    StateStoreDataKey::UserAvatarUrl(me),
                    StateStoreDataValue::UserAvatarUrl(photo),
                )
                .await;
        }
        Ok(())
    }

    /// The account's devices. An account that signed in with OAuth ends
    /// another device's session only on a page of its server's: such a row is
    /// `elsewhere`, and [`Self::account_device_pages`] says where.
    pub async fn account_devices(&self) -> Result<String> {
        let devices = self.client.devices().await.sdk()?.devices;
        let oauth = self.client.oauth().full_session().is_some();
        Ok(serde_json::to_string(
            &devices
                .iter()
                .map(|d| {
                    let current = self.client.device_id() == Some(d.device_id.as_ref());
                    let mut row = json!({
                        "id":d.device_id, "name":d.display_name, "seen":d.last_seen_ts,
                        "current":current
                    });
                    if oauth && !current {
                        row["elsewhere"] = json!(true);
                    }
                    row
                })
                .collect::<Vec<_>>(),
        )?)
    }

    /// The page of its server's account pages that signs each of the devices
    /// `ids` out, by ID, on an account that signed in with OAuth. Null when
    /// the server names none that is safe to open; an error when it could
    /// not be asked, which says nothing about that.
    pub async fn account_device_pages(&self, ids: Vec<OwnedDeviceId>) -> Result<String> {
        let homeserver = self.client.homeserver();
        let oauth = self.client.oauth();
        // The SDK retries a server's errors for ever.
        let asked =
            matrix_sdk_common::timeout::timeout(oauth.cached_server_metadata(), PORTAL_PATIENCE);
        let found = match asked.await {
            Ok(Ok(found)) => Some(found),
            Ok(Err(e)) if e.is_not_supported() => None,
            Ok(Err(_)) => anyhow::bail!("account pages: the server gave no usable answer"),
            Err(_) => anyhow::bail!("account pages: the server timed out"),
        };
        let pages: std::collections::BTreeMap<_, _> = ids
            .iter()
            .map(|id| {
                let page = found
                    .as_ref()
                    .and_then(|found| {
                        found.account_management_url_with_action(
                            AccountManagementActionData::DeviceDelete(DeviceDeleteData::new(id)),
                        )
                    })
                    .filter(|page| signin::check_page(page, &homeserver).is_ok());
                (id, page)
            })
            .collect();
        Ok(serde_json::to_string(&pages)?)
    }

    pub async fn rename_session(&self, id: String, name: String) -> Result<()> {
        ensure!(
            !id.is_empty() && !name.trim().is_empty(),
            "Missing device or name"
        );
        self.client
            .rename_device(&OwnedDeviceId::from(id), name.trim())
            .await
            .sdk()?;
        Ok(())
    }

    /// Signs another device out. The server may first ask for approval, as
    /// the answer's `stage` says: then again with its `session` and the
    /// `password`, `dummy`, or neither once the person has approved it on
    /// the answer's `page`.
    ///
    /// Never serialize a password back to the UI or log a server error body.
    pub async fn revoke_session(
        &self,
        id: String,
        session: Option<String>,
        password: Option<String>,
        dummy: bool,
    ) -> Result<String> {
        let device = OwnedDeviceId::from(id);
        ensure!(
            self.client
                .device_id()
                .is_some_and(|current| current != &*device),
            "Use sign out on this device"
        );
        let auth = if let Some(password) = password {
            let mut data = uiaa::Password::new(
                uiaa::UserIdentifier::Matrix(uiaa::MatrixUserIdentifier::new(self.user_id())),
                password,
            );
            data.session = session;
            Some(uiaa::AuthData::Password(data))
        } else if dummy {
            let mut data = uiaa::Dummy::new();
            data.session = session;
            Some(uiaa::AuthData::Dummy(data))
        } else {
            session.map(uiaa::AuthData::fallback_acknowledgement)
        };
        match self.client.delete_devices(&[device], auth).await {
            Ok(_) => Ok(r#"{"stage":"done"}"#.into()),
            Err(e) => match e.as_uiaa_response() {
                Some(info) => Ok(challenge(info, &self.client.homeserver())),
                None => anyhow::bail!("Device removal was not confirmed"),
            },
        }
    }

    pub(crate) const IGNORED: &'static str = "m.ignored_user_list";

    /// Reads the ignore list the store already has. Only the first read
    /// that works counts: after it /sync and [`Self::set_ignored`] keep the
    /// list, and the store lags a change this device has just made. A store
    /// that cannot be read is an error, never an empty list, and the next
    /// call reads again.
    pub(crate) async fn load_ignored(&self) -> Result<()> {
        use matrix_sdk::ruma::events::GlobalAccountDataEventType as T;
        self.ignored_loaded
            .get_or_try_init(|| async {
                if let Some(raw) = self
                    .client
                    .account()
                    .account_data_raw(T::from(Self::IGNORED))
                    .await
                    .sdk()?
                {
                    let content = raw.deserialize_as::<serde_json::Value>()?;
                    Self::replace_ignored(&self.ignored, &content);
                }
                anyhow::Ok(())
            })
            .await?;
        Ok(())
    }

    /// [`Self::load_ignored`] for what only shows the list: a store that
    /// cannot be read hides nobody yet, which is logged, and nothing is
    /// sent anywhere.
    pub(crate) async fn show_ignored(&self) {
        if let Err(e) = self.load_ignored().await {
            tracing::warn!("ignore list: {e:#}");
        }
    }

    /// Takes the server's `m.ignored_user_list` content as the whole list.
    pub(crate) fn replace_ignored(
        ignored: &tokio::sync::watch::Sender<std::collections::BTreeSet<String>>,
        content: &serde_json::Value,
    ) {
        Self::replace_ignored_if(ignored, content, || true);
    }

    /// [`Self::replace_ignored`] unless `newest` says, while nobody else can
    /// change the list, that this content is not the newest.
    pub(crate) fn replace_ignored_if(
        ignored: &tokio::sync::watch::Sender<std::collections::BTreeSet<String>>,
        content: &serde_json::Value,
        newest: impl FnOnce() -> bool,
    ) {
        let users: std::collections::BTreeSet<String> = content["ignored_users"]
            .as_object()
            .map(|users| users.keys().cloned().collect())
            .unwrap_or_default();
        ignored.send_if_modified(|current| {
            let changed = *current != users && newest();
            if changed {
                *current = users;
            }
            changed
        });
    }

    /// The Matrix user IDs this account ignores, sorted.
    pub async fn ignored_users(&self) -> Vec<String> {
        self.show_ignored().await;
        self.ignored.borrow().iter().cloned().collect()
    }

    /// Adds a user to the account's ignore list or takes them off it. Their
    /// messages leave every open timeline at once and return when they are
    /// taken off.
    pub async fn set_ignored(&self, user_id: &str, on: bool) -> Result<()> {
        let user = matrix_sdk::ruma::UserId::parse(user_id.trim())
            .map_err(|_| anyhow::anyhow!("Not a Matrix user ID"))?;
        ensure!(
            self.client.user_id() != Some(&*user),
            "You cannot ignore yourself"
        );
        use matrix_sdk::ruma::events::GlobalAccountDataEventType as T;
        // Each change sends the whole list, so it is built from the server's
        // own copy, read here, with this one person added or taken off. This
        // device's copy can be behind (another device changed the list since
        // the last sync) or missing (nothing synced yet, or a store that
        // would not read): sending that would take people off the list. The
        // server already has this device's earlier changes, which the store
        // only learns of when /sync echoes them. Any failure to read stops
        // here, before anything is sent.
        self.load_ignored().await?;
        let _one = self.ignore_lock.lock().await;
        let mut content = match self
            .client
            .account()
            .fetch_account_data(T::from(Self::IGNORED))
            .await
            .sdk()?
        {
            Some(raw) => raw.deserialize_as::<serde_json::Value>()?,
            None => serde_json::json!({}),
        };
        // The raw content, so an ID the server holds that this SDK would
        // reject, and anything else in the event, is sent back as it came.
        let users = content
            .as_object_mut()
            .map(|c| {
                c.entry("ignored_users")
                    .or_insert_with(|| serde_json::json!({}))
            })
            .and_then(|users| users.as_object_mut())
            .ok_or_else(|| anyhow::anyhow!("The server's ignore list could not be read"))?;
        let id = user.to_string();
        let changed = if !on {
            users.remove(&id).is_some()
        } else if users.contains_key(&id) {
            false
        } else {
            users.insert(id, serde_json::json!({}));
            true
        };
        if changed {
            self.client
                .account()
                .set_account_data_raw(
                    T::from(Self::IGNORED),
                    matrix_sdk::ruma::serde::Raw::new(&content)?.cast_unchecked(),
                )
                .await
                .sdk()?;
        }
        // Counted first, so that whoever finds it uncounted is replaced here.
        self.ignored_here
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        Self::replace_ignored(&self.ignored, &content);
        Ok(())
    }

    /// Calls `on_change` with the ignore list now and whenever it changes,
    /// here or on another device, until it returns false.
    pub async fn subscribe_ignored_until(
        &self,
        stop: crate::SubscriptionStop,
        on_change: impl Fn(Vec<String>) -> bool
        + matrix_sdk_common::SendOutsideWasm
        + matrix_sdk_common::SyncOutsideWasm
        + 'static,
    ) -> Result<()> {
        self.show_ignored().await;
        let mut rx = self.ignored.subscribe();
        self.spawn_subscription(stop, async move {
            loop {
                let list = rx.borrow_and_update().iter().cloned().collect();
                if !on_change(list) || rx.changed().await.is_err() {
                    break;
                }
            }
        });
        Ok(())
    }

    pub async fn logout_here(&self) -> Result<()> {
        // A renewal that lands from here on must not put the record back.
        self.tokens.retire();
        let ended = *self.sync_state.borrow() == crate::SIGNED_OUT;
        if ended {
            // The server has ended this session (sync stopped on that), so
            // there is nothing left to end there, and the person was told to
            // sign out. An OAuth server may by now refuse for reasons of its
            // own, such as having forgotten this app: whatever it says, the
            // account must be removable here.
            let goodbye = self.client.logout();
            let _ = matrix_sdk_common::timeout::timeout(goodbye, crate::GOODBYE).await;
        } else if let Err(e) = self.client.logout().await {
            // The same, learned only now.
            let ended = matches!(
                e.client_api_error_kind(),
                Some(matrix_sdk::ruma::api::error::ErrorKind::UnknownToken { .. })
            );
            if !ended {
                self.tokens.revive(&self.client);
                return Err(e).sdk();
            }
        }
        self.stop().await;
        Ok(())
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
mod tests {
    use super::*;

    fn url(s: &str) -> Url {
        Url::parse(s).unwrap()
    }

    fn asked(info: serde_json::Value) -> uiaa::UiaaInfo {
        serde_json::from_value(info).unwrap()
    }

    fn json_of(text: &str) -> serde_json::Value {
        serde_json::from_str(text).unwrap()
    }

    const SSO_PAGE: &str = "https://matrix.example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=example";

    #[test]
    fn challenges_only_offer_a_supported_remaining_stage() {
        for (steps, expected) in [
            (vec!["m.login.password"], "m.login.password"),
            (vec!["m.login.dummy"], "m.login.dummy"),
            (vec!["m.login.msisdn"], "unsupported"),
            (vec!["m.login.password", "m.login.sso"], "unsupported"),
        ] {
            let info = asked(json!({"flows":[{"stages":steps}],"params":{},"session":"example"}));
            let value = json_of(&challenge(&info, &url("https://matrix.example.org/")));
            assert_eq!(value, json!({"stage":expected,"session":"example"}));
        }
    }

    /// An account that has no password approves on the homeserver's own
    /// page. A password still goes first where the server takes one,
    /// whichever it names first.
    #[test]
    fn single_sign_on_is_approved_on_the_homeservers_own_page() {
        let home = url("https://matrix.example.org/");
        let sso = asked(json!({
            "flows": [{"stages": ["m.login.sso"]}], "params": {}, "session": "example",
        }));
        assert_eq!(
            json_of(&challenge(&sso, &home)),
            json!({"stage": "m.login.sso", "session": "example", "page": SSO_PAGE})
        );
        let both = asked(json!({
            "flows": [{"stages": ["m.login.sso"]}, {"stages": ["m.login.password"]}],
            "params": {}, "session": "example",
        }));
        assert_eq!(
            json_of(&challenge(&both, &home)),
            json!({"stage": "m.login.password", "session": "example"})
        );

        // What the server calls the session is only ever a value.
        let odd = asked(json!({
            "flows": [{"stages": ["m.login.sso"]}], "params": {}, "session": "a&b=c#d/../e",
        }));
        let (page, _) = browser_approval(&odd, &url("https://example.org/matrix")).unwrap();
        assert_eq!(
            page.as_str(),
            "https://example.org/matrix/_matrix/client/v3/auth/m.login.sso/fallback/web\
             ?session=a%26b%3Dc%23d%2F..%2Fe"
        );

        // Never in the clear, and never without a session to go on with.
        assert!(browser_approval(&sso, &url("http://matrix.example.org/")).is_none());
        let none = asked(json!({"flows": [{"stages": ["m.login.sso"]}], "params": {}}));
        assert!(browser_approval(&none, &home).is_none());
    }

    /// `m.oauth` names its page, which is held to what a sign-in's page is.
    #[test]
    fn an_approval_page_the_server_names_is_checked() {
        let home = url("https://matrix.example.org/");
        let named = |page: &str| {
            asked(json!({
                "flows": [{"stages": ["m.oauth"]}],
                "params": {"m.oauth": {"url": page}}, "session": "example",
            }))
        };
        let page = "https://account.example.org/account?action=org.matrix.cross_signing_reset";
        let (found, approved) = browser_approval(&named(page), &home).unwrap();
        assert_eq!(found.as_str(), page);
        assert_eq!(
            serde_json::to_value(&approved).unwrap(),
            json!({"type": "m.oauth", "session": "example"})
        );
        for page in [
            "http://account.example.org/account",
            "https://192.168.1.4/account",
            "javascript:alert(1)",
            "intent://account.example.org/",
            "",
        ] {
            assert!(browser_approval(&named(page), &home).is_none(), "{page}");
        }
        // It approves new keys, not the removal of a device.
        assert_eq!(
            json_of(&challenge(&named(page), &home))["stage"],
            "unsupported"
        );
    }

    #[tokio::test]
    async fn a_device_is_removed_once_the_person_approved_it_in_the_browser() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use std::sync::{
            Arc,
            atomic::{AtomicBool, Ordering::SeqCst},
        };
        use wiremock::{
            Mock, Request, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let approved = Arc::new(AtomicBool::new(false));
        let sent = Arc::new(std::sync::Mutex::new(Vec::<serde_json::Value>::new()));
        let (says, seen) = (approved.clone(), sent.clone());
        Mock::given(method("POST"))
            .and(path_regex(".*/delete_devices$"))
            .respond_with(move |req: &Request| {
                let body: serde_json::Value = req.body_json().unwrap();
                let goes_on = body["auth"]["session"] == "proof";
                seen.lock().unwrap().push(body);
                if goes_on && says.load(SeqCst) {
                    ResponseTemplate::new(200).set_body_json(json!({}))
                } else {
                    ResponseTemplate::new(401).set_body_json(json!({
                        "flows": [{"stages": ["m.login.sso"]}], "params": {}, "session": "proof",
                    }))
                }
            })
            .mount(server.server())
            .await;
        let revoke = |session: Option<&str>| {
            let session = session.map(str::to_owned);
            async {
                json_of(
                    &loom
                        .revoke_session("OTHER".into(), session, None, false)
                        .await
                        .unwrap(),
                )
            }
        };

        let page = format!(
            "{}/_matrix/client/v3/auth/m.login.sso/fallback/web?session=proof",
            server.uri()
        );
        let wants = json!({"stage": "m.login.sso", "session": "proof", "page": page});
        assert_eq!(revoke(None).await, wants);
        // Said to be done too early: the same page is still the way.
        assert_eq!(revoke(Some("proof")).await, wants);
        approved.store(true, SeqCst);
        assert_eq!(revoke(Some("proof")).await, json!({"stage": "done"}));
        let goes_on = json!({"devices": ["OTHER"], "auth": {"session": "proof"}});
        assert_eq!(
            *sent.lock().unwrap(),
            [json!({"devices": ["OTHER"]}), goes_on.clone(), goes_on]
        );
    }

    /// Where the account signed in with OAuth, another device's session
    /// ends on the server's account page, or nowhere Loom can offer.
    #[tokio::test]
    async fn an_oauth_account_signs_devices_out_on_the_page_its_server_names() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::ResponseTemplate;
        let metadata = |page: Option<&str>| {
            let mut found = json!({
                "issuer": "https://account.example.org/",
                "authorization_endpoint": "https://account.example.org/authorize",
                "token_endpoint": "https://account.example.org/token",
                "revocation_endpoint": "https://account.example.org/revoke",
                "registration_endpoint": "https://account.example.org/register",
                "response_types_supported": ["code"],
                "response_modes_supported": ["query", "fragment"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"],
                "account_management_actions_supported": ["org.matrix.session_end"],
            });
            if let Some(page) = page {
                found["account_management_uri"] = json!(page);
            }
            ResponseTemplate::new(200).set_body_json(found)
        };
        let none = |code| {
            ResponseTemplate::new(404).set_body_json(json!({"errcode": code, "error": "No"}))
        };
        for (answer, page) in [
            (
                metadata(Some("https://account.example.org/account/")),
                Some(
                    "https://account.example.org/account/\
                     ?action=org.matrix.session_end&device_id=OTHER%26x",
                ),
            ),
            (metadata(None), None),
            (metadata(Some("http://account.example.org/account/")), None),
            (metadata(Some("https://192.168.1.4/account/")), None),
            (none("M_UNRECOGNIZED"), None),
        ] {
            let server = MatrixMockServer::new().await;
            server
                .oauth()
                .mock_server_metadata()
                .respond_with(answer)
                .mount()
                .await;
            let client = server.client_builder().logged_in_with_oauth().build().await;
            let loom = LoomClient::new(client, std::env::temp_dir());
            let pages = loom.account_device_pages(vec!["OTHER&x".into()]).await;
            assert_eq!(json_of(&pages.unwrap()), json!({"OTHER&x": page}));
        }
    }

    /// Not to know the page is not the same as there being none, however the
    /// asking failed. The next time asks again.
    #[tokio::test]
    async fn a_server_that_could_not_be_asked_for_its_page_is_asked_again() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::ResponseTemplate;
        let refused = ResponseTemplate::new(403)
            .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "No"}));
        // Longer than anyone waits, on a clock that only the waits move.
        let slow = ResponseTemplate::new(200)
            .set_body_json(json!({}))
            .set_delay(std::time::Duration::from_secs(600));
        for (answer, said, waited) in [
            (refused, "no usable answer", 0),
            (slow, "timed out", PORTAL_PATIENCE.as_secs()),
        ] {
            let server = MatrixMockServer::new().await;
            let (seen, asked) = std::sync::mpsc::channel();
            server
                .oauth()
                .mock_server_metadata()
                .respond_with(move |_: &wiremock::Request| {
                    let _ = seen.send(());
                    answer.clone()
                })
                .up_to_n_times(1)
                .mount()
                .await;
            let client = server.client_builder().logged_in_with_oauth().build().await;
            let loom = LoomClient::new(client, std::env::temp_dir());
            if waited > 0 {
                // A paused clock stands still while this runs. Without it the
                // wait can be over before the server has the request, and the
                // next request gets the slow answer.
                tokio::task::spawn_blocking(move || asked.recv());
                tokio::time::pause();
            }
            let started = tokio::time::Instant::now();
            let e = loom.account_device_pages(vec!["OTHER".into()]).await;
            let took = started.elapsed().as_secs();
            if waited > 0 {
                tokio::time::resume();
            }
            let e = e.unwrap_err().to_string();
            assert!(e.contains(said), "{e}");
            assert_eq!(took, waited);

            server
                .oauth()
                .mock_server_metadata()
                .respond_with(ResponseTemplate::new(404).set_body_json(json!({
                    "errcode": "M_UNRECOGNIZED", "error": "No",
                })))
                .expect(1..)
                .mount()
                .await;
            let pages = loom.account_device_pages(vec!["OTHER".into()]).await;
            assert_eq!(json_of(&pages.unwrap()), json!({"OTHER": null}));
        }
    }

    /// The list does not wait for the server to say where devices are signed
    /// out.
    #[tokio::test]
    async fn an_oauth_accounts_devices_are_listed_without_asking_for_its_page() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        server
            .oauth()
            .mock_server_metadata()
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .expect(0)
            .mount()
            .await;
        let client = server.client_builder().logged_in_with_oauth().build().await;
        let local = client.device_id().unwrap().to_string();
        Mock::given(method("GET"))
            .and(path_regex(".*/devices$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"devices": [
                {"device_id": local}, {"device_id": "OTHER"},
            ]})))
            .mount(server.server())
            .await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let rows = json_of(&loom.account_devices().await.unwrap());
        assert!(rows[0].get("elsewhere").is_none());
        assert_eq!(rows[1]["elsewhere"], true);
    }

    /// A profile photo is media every server the account talks to keeps:
    /// where the picture was taken and on what does not go with it.
    #[tokio::test]
    async fn a_profile_photo_is_uploaded_without_what_the_camera_wrote_beside_it() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::{
            Mock, Request, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        Mock::given(method("GET"))
            .and(path_regex(r".*/media/config$"))
            .respond_with(
                ResponseTemplate::new(200).set_body_json(json!({"m.upload.size": 10_000_000})),
            )
            .mount(server.server())
            .await;
        let sent = std::sync::Arc::new(std::sync::Mutex::new(Vec::<Vec<u8>>::new()));
        let seen = sent.clone();
        Mock::given(method("POST"))
            .and(path_regex(r".*/media/v3/upload$"))
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.body.clone());
                ResponseTemplate::new(200)
                    .set_body_json(json!({"content_uri": "mxc://loom.test/me"}))
            })
            .expect(2)
            .mount(server.server())
            .await;
        Mock::given(method("PUT"))
            .and(path_regex(r".*/profile/.*/avatar_url$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .expect(2)
            .mount(server.server())
            .await;
        let holds =
            |bytes: &[u8], text: &str| bytes.windows(text.len()).any(|w| w == text.as_bytes());
        let jpeg = crate::photo::tests::jpeg_with_metadata(6);
        let png = crate::photo::tests::png_with_metadata();
        assert!(holds(&jpeg, "GPS") && holds(&png, "tEXt"));
        loom.update_avatar(jpeg).await.unwrap();
        loom.update_avatar(png).await.unwrap();
        // What can't be cleaned is not sent as it came.
        assert!(
            loom.update_avatar(b"\x89PNG\r\n\x1a\nrest".to_vec())
                .await
                .is_err()
        );
        let sent = sent.lock().unwrap().clone();
        assert_eq!(sent.len(), 2);
        assert!(sent[0].starts_with(&[0xff, 0xd8]) && sent[1].starts_with(b"\x89PNG"));
        for upload in &sent {
            for gone in [
                "GPS", "Cam", "made-up", "tEXt", "iTXt", "zTXt", "eXIf", "xmpmeta",
            ] {
                assert!(!holds(upload, gone), "{gone}");
            }
        }
    }

    /// #118: an account photo nobody could ask for is not an account
    /// without one, which the app would never ask about again.
    #[tokio::test]
    async fn an_account_photo_that_could_not_be_asked_for_is_an_error() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let not_found = json!({"errcode": "M_NOT_FOUND", "error": "Profile was not found"});
        let answers = [
            (500, json!({}), Err(())),
            (
                403,
                json!({"errcode": "M_FORBIDDEN", "error": "No"}),
                Err(()),
            ),
            (404, not_found, Ok(None)),
            (200, json!({}), Ok(None)),
            (200, json!({"avatar_url": null}), Ok(None)),
            (
                200,
                json!({"avatar_url": "mxc://loom.test/me"}),
                Ok(Some(r#"{"url":"mxc://loom.test/me"}"#.to_owned())),
            ),
        ];
        for (code, body, want) in answers {
            let server = MatrixMockServer::new().await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client, std::env::temp_dir());
            let profile = Mock::given(method("GET"))
                .and(path_regex(".*/profile/.*/avatar_url$"))
                .respond_with(ResponseTemplate::new(code).set_body_json(&body))
                .mount_as_scoped(server.server())
                .await;
            let got = loom.own_avatar().await.map_err(|_| ());
            assert_eq!(got, want, "{code} {body}");
            // A known photo needs no server.
            drop(profile);
            if let Ok(Some(_)) = want {
                assert_eq!(loom.own_avatar().await.map_err(|_| ()), want);
            }
        }
    }

    /// The photo just chosen is this account's photo, not the one the SDK
    /// kept from before, also when the server answers no question after it.
    #[tokio::test]
    async fn a_new_profile_photo_replaces_the_one_known_before() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let profile = |code: u16, body: serde_json::Value| {
            Mock::given(method("GET"))
                .and(path_regex(".*/profile/.*/avatar_url$"))
                .respond_with(ResponseTemplate::new(code).set_body_json(body))
                .mount_as_scoped(server.server())
        };
        let answer = |verb: &str, path: &str, body: serde_json::Value| {
            Mock::given(method(verb))
                .and(path_regex(path))
                .respond_with(ResponseTemplate::new(200).set_body_json(body))
                .mount(server.server())
        };
        answer(
            "GET",
            ".*/media/config$",
            json!({"m.upload.size": 10_000_000}),
        )
        .await;
        answer(
            "POST",
            ".*/media/v3/upload$",
            json!({"content_uri": "mxc://loom.test/new"}),
        )
        .await;
        answer("PUT", ".*/profile/.*/avatar_url$", json!({})).await;
        let before = profile(200, json!({"avatar_url": "mxc://loom.test/old"})).await;
        assert!(loom.own_avatar().await.unwrap().unwrap().contains("old"));
        drop(before);
        let _after = profile(500, json!({})).await;
        loom.update_avatar(crate::photo::tests::png_with_metadata())
            .await
            .unwrap();
        assert!(loom.own_avatar().await.unwrap().unwrap().contains("new"));
    }

    #[tokio::test]
    async fn session_controls_preserve_local_identity_and_wait_for_server_confirmation() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{body_json, method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let local = client.device_id().unwrap().to_string();
        let loom = LoomClient::new(client, std::env::temp_dir());
        Mock::given(method("GET"))
            .and(path_regex(".*/devices$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"devices":[
                {"device_id":local, "display_name":"Same name"},
                {"device_id":"OTHER", "display_name":"Same name", "last_seen_ts":123}
            ]})))
            .expect(1)
            .mount(server.server())
            .await;
        let rows: serde_json::Value =
            serde_json::from_str(&loom.account_devices().await.unwrap()).unwrap();
        assert_eq!(rows[0]["current"], true);
        assert_eq!(rows[1]["current"], false);
        assert_eq!(rows[1]["seen"], 123);
        // An account with a password removes devices here.
        assert!(rows[1].get("elsewhere").is_none());
        assert!(loom.revoke_session(local, None, None, false).await.is_err());
        Mock::given(method("POST"))
            .and(path_regex(".*/delete_devices$"))
            .and(body_json(json!({"devices":["OTHER"]})))
            .respond_with(ResponseTemplate::new(401).set_body_json(
                json!({"flows":[{"stages":["m.login.dummy"]}],"params":{},"session":"proof"}),
            ))
            .expect(1)
            .mount(server.server())
            .await;
        let challenge: serde_json::Value = serde_json::from_str(
            &loom
                .revoke_session("OTHER".into(), None, None, false)
                .await
                .unwrap(),
        )
        .unwrap();
        assert_eq!(challenge["stage"], "m.login.dummy");
        assert_eq!(challenge["session"], "proof");
        Mock::given(method("POST"))
            .and(path_regex(".*/delete_devices$"))
            .and(body_json(
                json!({"devices":["OTHER"],"auth":{"type":"m.login.dummy","session":"proof"}}),
            ))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .expect(1)
            .mount(server.server())
            .await;
        assert_eq!(
            loom.revoke_session("OTHER".into(), Some("proof".into()), None, true)
                .await
                .unwrap(),
            r#"{"stage":"done"}"#
        );
    }

    /// A homeserver's `m.ignored_user_list`: what a GET returns (not found
    /// while there is none), replaced by each PUT, and every PUT's body.
    type Served =
        std::sync::Arc<std::sync::Mutex<(Option<serde_json::Value>, Vec<serde_json::Value>)>>;

    async fn serve_ignored(
        server: &matrix_sdk::test_utils::mocks::MatrixMockServer,
        list: Option<serde_json::Value>,
    ) -> Served {
        use wiremock::{
            Mock, Request, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let served = Served::new((list, Vec::new()).into());
        let path = ".*/account_data/m\\.ignored_user_list$";
        let read = served.clone();
        Mock::given(method("GET"))
            .and(path_regex(path))
            .respond_with(move |_: &Request| match &read.lock().unwrap().0 {
                Some(list) => ResponseTemplate::new(200).set_body_json(list),
                None => ResponseTemplate::new(404)
                    .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "Not found"})),
            })
            .mount(server.server())
            .await;
        let write = served.clone();
        Mock::given(method("PUT"))
            .and(path_regex(path))
            .respond_with(move |request: &Request| {
                let body: serde_json::Value = request.body_json().unwrap();
                let mut served = write.lock().unwrap();
                served.0 = Some(body.clone());
                served.1.push(body);
                ResponseTemplate::new(200).set_body_json(json!({}))
            })
            .mount(server.server())
            .await;
        served
    }

    #[tokio::test]
    async fn ignoring_someone_updates_the_account_list_and_empties_their_messages() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!lounge:loom.test");
        let message = |id: &str, sender: &str, body: &str| {
            json!({"type":"m.room.message","sender":sender,"event_id":id,
                "origin_server_ts":1_700_000_000_000u64,
                "content":{"msgtype":"m.text","body":body}})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch":"one","rooms":{"join":{room.as_str():{"timeline":{"events":[
                    message("$a", "@pest:loom.test", "buy my coins"),
                    message("$b", "@friend:loom.test", "lunch?"),
                ]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();

        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_timeline(room.as_str(), move |items| {
            let _ = tx.send(
                items
                    .into_iter()
                    .filter(|i| i.kind == "text")
                    .map(|i| i.body)
                    .collect::<Vec<_>>(),
            );
        })
        .await
        .unwrap();
        let mut until = async |want: &[&str]| {
            tokio::time::timeout(Duration::from_secs(5), async {
                while let Some(bodies) = rx.recv().await {
                    if bodies == want {
                        return;
                    }
                }
                panic!("timeline stopped");
            })
            .await
            .unwrap_or_else(|_| panic!("never showed {want:?}"));
        };
        until(&["buy my coins", "lunch?"]).await;

        assert!(loom.ignored_users().await.is_empty());
        assert!(loom.set_ignored("pest", true).await.is_err());
        assert!(loom.set_ignored(&me, true).await.is_err());
        let served = serve_ignored(&server, None).await;
        loom.set_ignored("@pest:loom.test", true).await.unwrap();
        assert_eq!(
            served.lock().unwrap().1,
            [json!({"ignored_users":{"@pest:loom.test":{}}})]
        );
        assert_eq!(loom.ignored_users().await, ["@pest:loom.test"]);
        until(&["lunch?"]).await;

        // Another device's change arrives over /sync and replaces the list.
        LoomClient::replace_ignored(
            &loom.ignored,
            &json!({"ignored_users":{"@friend:loom.test":{}}}),
        );
        assert_eq!(loom.ignored_users().await, ["@friend:loom.test"]);
        until(&["buy my coins"]).await;
        LoomClient::replace_ignored(&loom.ignored, &json!({}));
        until(&["buy my coins", "lunch?"]).await;
        loom.stop().await;
    }

    #[tokio::test]
    /// The store only learns of a change when /sync echoes it, so a second
    /// change made before that must still carry the first (#252).
    async fn ignore_changes_made_before_a_sync_all_stick() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let (pest, bore) = ("@pest:loom.test", "@bore:loom.test");
        // No sync runs in this test: the store never hears of any change.
        let served = serve_ignored(&server, None).await;
        loom.set_ignored(pest, true).await.unwrap();
        loom.set_ignored(bore, true).await.unwrap();
        assert_eq!(loom.ignored_users().await, [bore, pest]);
        // Ignoring someone already on the list sends nothing.
        loom.set_ignored(pest, true).await.unwrap();
        assert_eq!(
            served.lock().unwrap().1,
            [
                json!({"ignored_users": {pest: {}}}),
                json!({"ignored_users": {pest: {}, bore: {}}})
            ]
        );

        // Two taps on "Stop ignoring" at once: one goes first, whichever it
        // is, and the other sends what is left.
        let (a, b) = tokio::join!(loom.set_ignored(pest, false), loom.set_ignored(bore, false));
        a.unwrap();
        b.unwrap();
        assert!(loom.ignored_users().await.is_empty());
        let sent = served.lock().unwrap().1.clone();
        assert_eq!(sent.len(), 4);
        assert_eq!(sent[2]["ignored_users"].as_object().unwrap().len(), 1);
        assert_eq!(sent[3], json!({"ignored_users": {}}));
    }

    #[tokio::test]
    /// Each change sends the whole list. One built from a list that could
    /// not be read would take everyone off it, so nothing is sent (#252).
    async fn an_ignore_list_that_cannot_be_read_is_not_overwritten() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let path = ".*/account_data/m\\.ignored_user_list$";
        let pest = "@pest:loom.test";
        for unreadable in [
            // The server is down.
            ResponseTemplate::new(500)
                .set_body_json(json!({"errcode": "M_UNKNOWN", "error": "Try again"})),
            // An answer that is no account data at all.
            ResponseTemplate::new(404).set_body_string("no such page"),
            ResponseTemplate::new(200).set_body_string("<html>sign in</html>"),
            // A list this client cannot add a person to.
            ResponseTemplate::new(200).set_body_json(json!({"ignored_users": ["@old:loom.test"]})),
        ] {
            let _read = Mock::given(method("GET"))
                .and(path_regex(path))
                .respond_with(unreadable)
                .expect(2)
                .mount_as_scoped(server.server())
                .await;
            let _never = Mock::given(method("PUT"))
                .and(path_regex(path))
                .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
                .expect(0)
                .mount_as_scoped(server.server())
                .await;
            assert!(loom.set_ignored(pest, true).await.is_err());
            assert!(loom.set_ignored(pest, false).await.is_err());
            assert!(loom.ignored_users().await.is_empty());
        }
        // Once it reads, the change goes through with the list intact.
        let served = serve_ignored(
            &server,
            Some(json!({"ignored_users": {"@old:loom.test": {}}})),
        )
        .await;
        loom.set_ignored(pest, true).await.unwrap();
        assert_eq!(
            served.lock().unwrap().1,
            [json!({"ignored_users": {"@old:loom.test": {}, pest: {}}})]
        );
    }

    #[tokio::test]
    /// Another device changes the list and no sync has told this one yet, or
    /// this one has never synced: adding or removing one person here keeps
    /// everything the server has (#252).
    async fn a_change_on_another_device_survives_a_change_here() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let (pest, bore, old, late) = (
            "@pest:loom.test",
            "@bore:loom.test",
            "@old:loom.test",
            "@late:loom.test",
        );
        // Signed in a moment ago: the store has no list, the server has one.
        let served = serve_ignored(
            &server,
            Some(json!({"ignored_users": {old: {"since": 1}}, "org.example.note": "kept"})),
        )
        .await;
        assert!(loom.ignored_users().await.is_empty());
        loom.set_ignored(pest, true).await.unwrap();
        assert_eq!(
            served.lock().unwrap().0,
            Some(
                json!({"ignored_users": {old: {"since": 1}, pest: {}}, "org.example.note": "kept"})
            )
        );
        assert_eq!(loom.ignored_users().await, [old, pest]);

        // Another device ignores one more person and stops ignoring one.
        served.lock().unwrap().0 = Some(json!({"ignored_users": {pest: {}, late: {}}}));
        loom.set_ignored(bore, true).await.unwrap();
        assert_eq!(
            served.lock().unwrap().0,
            Some(json!({"ignored_users": {pest: {}, late: {}, bore: {}}}))
        );
        assert_eq!(loom.ignored_users().await, [bore, late, pest]);

        served.lock().unwrap().0 =
            Some(json!({"ignored_users": {pest: {}, late: {}, bore: {}, old: {}}}));
        loom.set_ignored(pest, false).await.unwrap();
        assert_eq!(
            served.lock().unwrap().0,
            Some(json!({"ignored_users": {late: {}, bore: {}, old: {}}}))
        );

        // A change that is already made sends nothing, and still shows what
        // the server has.
        served.lock().unwrap().0 = Some(json!({"ignored_users": {bore: {}}}));
        let sent = served.lock().unwrap().1.len();
        loom.set_ignored(bore, true).await.unwrap();
        loom.set_ignored(pest, false).await.unwrap();
        assert_eq!(served.lock().unwrap().1.len(), sent);
        assert_eq!(loom.ignored_users().await, [bore]);
    }

    #[tokio::test]
    /// A push's short sync takes the response the sync loop will never see:
    /// an ignore list another device changed is kept from it too (#252).
    async fn a_push_sync_takes_the_ignore_list_another_device_changed() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        assert!(loom.ignored_users().await.is_empty());
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "one", "account_data": {"events": [
                    {"type": "m.ignored_user_list",
                        "content": {"ignored_users": {"@pest:loom.test": {}}}},
                ]}}),
            )
            .mount()
            .await;
        loom.catch_up().await.unwrap();
        assert_eq!(loom.ignored_users().await, ["@pest:loom.test"]);
    }

    /// A push's short sync on a client whose sync loop never runs. It is the
    /// only one to see its response.
    async fn push(
        server: &matrix_sdk::test_utils::mocks::MatrixMockServer,
        loom: &LoomClient,
        body: serde_json::Value,
    ) {
        let _sync = server
            .mock_sync()
            .respond_with_code_and_json(200, body)
            .mount_as_scoped()
            .await;
        loom.catch_up().await.unwrap();
    }

    fn global(batch: &str, kind: &str, content: serde_json::Value) -> serde_json::Value {
        json!({"next_batch": batch,
            "account_data": {"events": [{"type": kind, "content": content}]}})
    }

    /// Messages deleted for this account on another device go at once, not
    /// when the store is next read, which nothing here does (#453).
    #[tokio::test]
    async fn a_push_sync_takes_the_messages_another_device_deleted_for_me() {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let mut hidden = loom.hidden.subscribe();
        let list = json!({"events": ["$gone"]});
        push(&server, &loom, global("one", LoomClient::HIDDEN, list)).await;
        assert!(hidden.has_changed().unwrap());
        assert!(hidden.borrow_and_update().contains("$gone"));
        loom.stop().await;
    }

    #[tokio::test]
    async fn a_push_sync_has_a_changed_address_book_read_again() {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let (tx, mut books) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_contacts_until(Default::default(), move |v| tx.send(v).is_ok())
            .await
            .unwrap();
        let book = json!({"encrypted": {}});
        push(&server, &loom, global("one", crate::contacts::BOOK, book)).await;
        let told = tokio::time::timeout(std::time::Duration::from_secs(5), books.recv()).await;
        assert!(told.expect("the contacts are read again").is_some());
        loom.stop().await;
    }

    #[tokio::test]
    async fn a_push_sync_has_the_rows_it_changed_summarized_again() {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        let mut changes = loom.changes.subscribe();
        // Which chats are direct can change any row.
        let direct = json!({"@friend:loom.test": ["!lounge:loom.test"]});
        push(&server, &loom, global("one", "m.direct", direct)).await;
        assert!(changes.try_recv().expect("told of the change").all);
        // A message changes its own room's.
        let message = json!({"type":"m.room.message","sender":"@friend:loom.test",
            "event_id":"$a","origin_server_ts":10,
            "content":{"msgtype":"m.text","body":"lunch?"}});
        let joined = json!({"!lounge:loom.test": {"timeline": {"events": [message]}}});
        let body = json!({"next_batch": "two", "rooms": {"join": joined}});
        push(&server, &loom, body).await;
        let stale = changes.try_recv().unwrap();
        assert!(!stale.all);
        assert!(stale.rooms.iter().eq(["!lounge:loom.test"]));
        // Nothing new, nothing to say.
        push(&server, &loom, json!({"next_batch": "three"})).await;
        assert!(changes.try_recv().is_err());
        loom.stop().await;
    }

    /// A response the SDK has stored, whose sync then hangs in its key
    /// requests until it is given up. The next one starts after it.
    async fn hanging_sync(server: &matrix_sdk::test_utils::mocks::MatrixMockServer) {
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let slow = ResponseTemplate::new(200)
            .set_body_json(json!({"one_time_key_counts": {}}))
            .set_delay(std::time::Duration::from_secs(60));
        Mock::given(path_regex("/keys/upload$"))
            .respond_with(slow)
            .mount(server.server())
            .await;
        let event = |kind: &str, content| json!({"type": kind, "content": content});
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "lost",
                "device_one_time_keys_count": {"signed_curve25519": 0},
                "account_data": {"events": [
                    event(LoomClient::IGNORED, ignore_list(&[PEST])),
                    event(LoomClient::HIDDEN, json!({"events": ["$gone"]})),
                    event(crate::contacts::BOOK, json!({"encrypted": {}})),
                ]}}),
            )
            .mount()
            .await;
    }

    /// A client whose first sync, with nothing in it, went well.
    async fn synced_once(server: &matrix_sdk::test_utils::mocks::MatrixMockServer) -> LoomClient {
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let client = server.client_builder().build().await;
        let mut loom = LoomClient::new(client, std::env::temp_dir());
        let wait = std::time::Duration::from_secs(3);
        loom.deadlines = (wait, wait);
        let counts = json!({"one_time_key_counts": {"signed_curve25519": 50}});
        let _keys = Mock::given(path_regex("/keys/upload$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(counts))
            .mount_as_scoped(server.server())
            .await;
        push(server, &loom, json!({"next_batch": "one"})).await;
        loom
    }

    /// What a sync that was given up had already stored is taken all the
    /// same: no later sync brings it again (#453).
    #[tokio::test]
    async fn a_sync_given_up_after_its_response_was_stored_loses_nothing() {
        for push in [true, false] {
            let server = crate::tests::own_server().await;
            let loom = synced_once(&server).await;
            loom.load_ignored().await.unwrap();
            let mut changes = loom.changes.subscribe();
            let mut books = loom.contacts_updates.subscribe();
            hanging_sync(&server).await;
            if push {
                assert!(loom.catch_up().await.is_err());
            } else {
                loom.observe_sync(|_| true).await.unwrap();
                let mut hidden = loom.hidden.subscribe();
                let wait = std::time::Duration::from_secs(10);
                tokio::time::timeout(wait, hidden.wait_for(|all| !all.is_empty()))
                    .await
                    .expect("the list is read from the store")
                    .unwrap();
                // Sent last.
                tokio::time::timeout(wait, changes.recv())
                    .await
                    .unwrap()
                    .unwrap();
            }
            assert!(loom.hidden.borrow().contains("$gone"));
            assert!(loom.ignored.borrow().contains(PEST));
            assert!(books.has_changed().unwrap());
            if push {
                assert!(changes.try_recv().unwrap().all);
                // Failing again brings nothing new.
                books.borrow_and_update();
                assert!(loom.catch_up().await.is_err());
                assert!(changes.try_recv().is_err());
                assert!(!books.has_changed().unwrap());
            }
            loom.stop().await;
        }
    }

    /// The store of a sync that was given up is behind a person ignored here
    /// in the meantime.
    #[tokio::test]
    async fn a_sync_given_up_does_not_undo_a_newer_ignore() {
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = crate::tests::own_server().await;
        let loom = synced_once(&server).await;
        loom.load_ignored().await.unwrap();
        hanging_sync(&server).await;
        // The server has both changes by the time this one is made.
        Mock::given(path_regex("/account_data/m.ignored_user_list$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(ignore_list(&[PEST])))
            .mount(server.server())
            .await;
        let (lost, set) = tokio::join!(loom.catch_up(), async {
            while crate::sync_token(&loom.client).await.as_deref() != Some("lost") {
                tokio::time::sleep(std::time::Duration::from_millis(5)).await;
            }
            loom.set_ignored("@other:loom.test", true).await
        });
        assert!(lost.is_err());
        set.unwrap();
        assert!(loom.hidden.borrow().contains("$gone"));
        let both = ["@other:loom.test", PEST];
        assert!(loom.ignored.borrow().iter().eq(both));
        loom.stop().await;
    }

    #[tokio::test]
    /// The inbox row of a room whose newest message is an ignored person's
    /// shows the newest message by anyone else (#252).
    async fn an_ignored_persons_message_is_not_the_rooms_preview() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!lounge:loom.test");
        let message = |id: &str, sender: &str, ts: u64, body: &str| {
            json!({"type":"m.room.message","sender":sender,"event_id":id,
                "origin_server_ts":ts,"content":{"msgtype":"m.text","body":body}})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch":"one","rooms":{"join":{room.as_str():{"timeline":{"events":[
                    message("$a", "@friend:loom.test", 10, "lunch?"),
                    message("$b", "@pest:loom.test", 20, "buy my coins"),
                ]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let (cache, _keep) = client.event_cache().unwrap().room(room).await.unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(5), async {
            while cache.events().await.unwrap().len() < 2 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        let row_without = async |muted: &[&str], hidden: &[&str]| {
            let muted = muted.iter().map(|u| (*u).to_owned()).collect();
            let hidden = hidden.iter().map(|id| (*id).to_owned()).collect();
            let room = loom.room(room.as_str()).unwrap();
            let r = crate::summarize_without(&room, &json!({}), &muted, &hidden).await;
            (r.last_sender, r.last_message, r.last_ts)
        };
        let row = async |muted: &[&str]| row_without(muted, &[]).await;
        assert_eq!(
            row(&[]).await,
            (
                Some("@pest:loom.test".into()),
                Some("buy my coins".into()),
                Some(20)
            )
        );
        assert_eq!(
            row(&["@pest:loom.test"]).await,
            (
                Some("@friend:loom.test".into()),
                Some("lunch?".into()),
                Some(10)
            )
        );
        // Everyone who spoke is ignored: no preview at all.
        assert_eq!(
            row(&["@pest:loom.test", "@friend:loom.test"]).await,
            (None, None, None)
        );
        // A message deleted for this account only is passed over too.
        assert_eq!(
            row_without(&[], &["$b"]).await,
            (
                Some("@friend:loom.test".into()),
                Some("lunch?".into()),
                Some(10)
            )
        );

        // The room list follows as it happens.
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rows| {
            let _ = tx.send(rows.into_iter().next().and_then(|r| r.last_message));
        })
        .await
        .unwrap();
        let mut until = async |want: &str| {
            tokio::time::timeout(std::time::Duration::from_secs(5), async {
                while rx.recv().await.unwrap().as_deref() != Some(want) {}
            })
            .await
            .unwrap_or_else(|_| panic!("the row never showed {want:?}"));
        };
        until("buy my coins").await;
        LoomClient::merge_hidden(&loom.hidden, &json!({"events": ["$b"]}));
        until("lunch?").await;
    }

    /// The unread counts the room list shows, as each room's name in its ID.
    type Counts = std::collections::BTreeMap<String, u64>;

    /// Follows the room list, for its unread counts.
    async fn unread_counts(loom: &LoomClient) -> tokio::sync::mpsc::UnboundedReceiver<Counts> {
        let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rows| {
            let name = |id: &str| id[1..id.find(':').unwrap()].to_owned();
            let _ = tx.send(rows.iter().map(|r| (name(&r.id), r.unread)).collect());
        })
        .await
        .unwrap();
        rx
    }

    /// Waits until the room list shows exactly these unread counts.
    async fn shows(rx: &mut tokio::sync::mpsc::UnboundedReceiver<Counts>, want: &[(&str, u64)]) {
        let want: Counts = want.iter().map(|(id, n)| ((*id).to_owned(), *n)).collect();
        let mut last = None;
        let found = tokio::time::timeout(std::time::Duration::from_secs(5), async {
            loop {
                last = rx.recv().await;
                if last.as_ref() == Some(&want) {
                    break;
                }
            }
        });
        let found = found.await.is_ok();
        assert!(found, "never showed {want:?}, last {last:?}");
    }

    fn text_event(id: &str, sender: &str, ts: u64) -> serde_json::Value {
        json!({"type":"m.room.message","sender":sender,"event_id":id,
            "origin_server_ts":ts,"content":{"msgtype":"m.text","body":"hi"}})
    }

    const PEST: &str = "@pest:loom.test";

    /// "pesky" has two unread messages, both from the pest; "mixed" has one
    /// of theirs between two of a friend's.
    async fn two_unread_rooms(
        server: &matrix_sdk::test_utils::mocks::MatrixMockServer,
        loom: &LoomClient,
    ) {
        let friend = "@friend:loom.test";
        let body = json!({"next_batch": "one", "rooms": {"join": {
            "!pesky:loom.test": {"timeline": {"events": [
                text_event("$p1", PEST, 10), text_event("$p2", PEST, 20),
            ]}},
            "!mixed:loom.test": {"timeline": {"events": [
                text_event("$m1", friend, 11), text_event("$m2", PEST, 12),
                text_event("$m3", friend, 13),
            ]}},
        }}});
        push(server, loom, body).await;
    }

    fn ignore_list(users: &[&str]) -> serde_json::Value {
        let users: serde_json::Map<_, _> =
            users.iter().map(|u| ((*u).to_owned(), json!({}))).collect();
        json!({ "ignored_users": users })
    }

    /// What someone wrote stops counting as unread the moment they are
    /// ignored, with no further message, and counts again if they are taken
    /// off the list (#252).
    #[tokio::test]
    async fn an_ignored_persons_messages_are_not_unread() {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        two_unread_rooms(&server, &loom).await;
        let mut rows = unread_counts(&loom).await;
        shows(&mut rows, &[("pesky", 2), ("mixed", 3)]).await;
        LoomClient::replace_ignored(&loom.ignored, &ignore_list(&[PEST]));
        shows(&mut rows, &[("pesky", 0), ("mixed", 2)]).await;
        LoomClient::replace_ignored(&loom.ignored, &ignore_list(&[]));
        shows(&mut rows, &[("pesky", 2), ("mixed", 3)]).await;
        loom.stop().await;
    }

    /// Once the server has the list, the SDK forgets every room's messages
    /// but not how many were unread. What is left must not count the ignored
    /// person again, whichever device made the change (#252).
    #[tokio::test]
    async fn an_ignored_persons_messages_stay_read_once_the_server_has_the_list() {
        for here in [true, false] {
            let server = crate::tests::own_server().await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client.clone(), std::env::temp_dir());
            two_unread_rooms(&server, &loom).await;
            let mut rows = unread_counts(&loom).await;
            shows(&mut rows, &[("pesky", 2), ("mixed", 3)]).await;
            if here {
                LoomClient::replace_ignored(&loom.ignored, &ignore_list(&[PEST]));
                shows(&mut rows, &[("pesky", 0), ("mixed", 2)]).await;
            }
            let list = async |batch: &str, users: &[&str]| {
                let event = json!({"type": LoomClient::IGNORED, "content": ignore_list(users)});
                let body = json!({"next_batch": batch, "account_data": {"events": [event]}});
                push(&server, &loom, body).await;
                let id = matrix_sdk::ruma::room_id!("!mixed:loom.test");
                let (cache, _keep) = client.event_cache().unwrap().room(id).await.unwrap();
                tokio::time::timeout(std::time::Duration::from_secs(5), async {
                    while !cache.events().await.unwrap().is_empty() {
                        tokio::task::yield_now().await;
                    }
                })
                .await
                .expect("the SDK forgets the messages");
                let _ = loom.changes.send(crate::Stale {
                    all: true,
                    ..Default::default()
                });
            };
            list("two", &[PEST]).await;
            // The passes that follow all say so, not only the first.
            for _ in 0..2 {
                shows(&mut rows, &[("pesky", 0), ("mixed", 2)]).await;
                let _ = loom.changes.send(crate::Stale {
                    all: true,
                    ..Default::default()
                });
            }
            while rows.try_recv().is_ok() {}
            let _ = loom.changes.send(crate::Stale {
                all: true,
                ..Default::default()
            });
            let next = tokio::time::timeout(std::time::Duration::from_secs(5), rows.recv());
            let next = next.await.unwrap().unwrap();
            assert_eq!((next["pesky"], next["mixed"]), (0, 2));
            // Off the list again before anything was read or written.
            list("three", &[]).await;
            shows(&mut rows, &[("pesky", 2), ("mixed", 3)]).await;
            // A new message has the SDK count what it knows, which is that.
            let body = json!({"next_batch": "four", "rooms": {"join": {
                "!pesky:loom.test": {"timeline": {"events": [text_event("$p3", PEST, 30)]}},
            }}});
            push(&server, &loom, body).await;
            shows(&mut rows, &[("pesky", 1), ("mixed", 3)]).await;
            loom.stop().await;
        }
    }

    /// The SDK also forgets the messages of rooms that have nothing to do
    /// with who was ignored. They keep their preview and their place (#252).
    #[tokio::test]
    async fn ignoring_someone_leaves_other_previews_alone() {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client, std::env::temp_dir());
        two_unread_rooms(&server, &loom).await;
        let (tx, mut rows) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |all| {
            let row = |r: crate::RoomSummary| (r.id, (r.last_sender, r.last_message, r.last_ts));
            let _ = tx.send(
                all.into_iter()
                    .map(row)
                    .collect::<std::collections::HashMap<_, _>>(),
            );
        })
        .await
        .unwrap();
        let mixed = "!mixed:loom.test";
        let friend = (
            Some("@friend:loom.test".to_owned()),
            Some("hi".to_owned()),
            Some(13),
        );
        let wait = std::time::Duration::from_secs(5);
        let shown = async { while rows.recv().await.unwrap().get(mixed) != Some(&friend) {} };
        tokio::time::timeout(wait, shown).await.unwrap();
        let event = json!({"type": LoomClient::IGNORED, "content": ignore_list(&[PEST])});
        let body = json!({"next_batch": "two", "account_data": {"events": [event]}});
        push(&server, &loom, body).await;
        // Every pass from here on, however late the SDK's own news is.
        let end = tokio::time::Instant::now() + std::time::Duration::from_secs(2);
        while let Ok(all) = tokio::time::timeout_at(end, rows.recv()).await {
            assert_eq!(all.unwrap().get(mixed), Some(&friend));
        }
        // It was kept though its message was gone.
        emptied(
            loom.client(),
            matrix_sdk::ruma::room_id!("!mixed:loom.test"),
        )
        .await;
        loom.stop().await;
    }

    /// A preview kept for want of the message itself goes once that message
    /// does: hidden for this account, deleted for everyone, or edited.
    #[tokio::test]
    async fn a_kept_preview_goes_with_its_message() {
        for how in ["hidden", "deleted", "edited", "deleted, and forgotten too"] {
            let server = crate::tests::own_server().await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client.clone(), std::env::temp_dir());
            let friend = "@friend:loom.test";
            let mut secret = text_event("$m1", friend, 13);
            secret["content"]["body"] = json!("the code is 1234");
            let mixed = "!mixed:loom.test";
            let joined = |events: serde_json::Value| json!({"join": {mixed: {"timeline": {"events": events}}}});
            let body = json!({"next_batch": "one", "rooms": joined(json!([secret]))});
            push(&server, &loom, body).await;
            let (tx, mut rows) = tokio::sync::mpsc::unbounded_channel();
            loom.subscribe_rooms(move |all| {
                let _ = tx.send(all.into_iter().next().and_then(|r| r.last_message));
            })
            .await
            .unwrap();
            let wait = std::time::Duration::from_secs(5);
            let mut until = async |want: &dyn Fn(Option<&str>) -> bool| {
                tokio::time::timeout(wait, async {
                    while !want(rows.recv().await.unwrap().as_deref()) {}
                })
                .await
                .unwrap_or_else(|_| panic!("{how}: the row never changed"));
            };
            until(&|now| now == Some("the code is 1234")).await;
            let id = matrix_sdk::ruma::room_id!("!mixed:loom.test");
            let caches = client.event_cache().unwrap();
            let (cache, _keep) = caches.room(id).await.unwrap();
            caches.clear_all_rooms().await.unwrap();
            assert!(cache.events().await.unwrap().is_empty());
            let again = || {
                let _ = loom.changes.send(crate::Stale {
                    all: true,
                    ..Default::default()
                });
            };
            again();
            until(&|now| now == Some("the code is 1234")).await;
            let redaction = json!({"type": "m.room.redaction", "sender": friend,
                "event_id": "$r", "origin_server_ts": 14, "redacts": "$m1",
                "content": {"redacts": "$m1"}});
            let edit = json!({"type": "m.room.message", "sender": friend,
                "event_id": "$e", "origin_server_ts": 14,
                "content": {"msgtype": "m.text", "body": "* never mind",
                    "m.new_content": {"msgtype": "m.text", "body": "never mind"},
                    "m.relates_to": {"rel_type": "m.replace", "event_id": "$m1"}}});
            match how {
                "hidden" => loom.hidden.send_modify(|all| {
                    all.insert("$m1".to_owned());
                }),
                _ => {
                    let event = if how == "edited" { edit } else { redaction };
                    let body = json!({"next_batch": "two", "rooms": joined(json!([event]))});
                    push(&server, &loom, body).await;
                    if how.ends_with("too") {
                        caches.clear_all_rooms().await.unwrap();
                    }
                }
            }
            until(&|now| !now.is_some_and(|text| text.contains("1234"))).await;
            // Nor does a later pass bring it back.
            caches.clear_all_rooms().await.unwrap();
            again();
            until(&|now| !now.is_some_and(|text| text.contains("1234"))).await;
            loom.stop().await;
        }
    }

    /// Whether an ignored person wrote it cannot be told of a preview whose
    /// sender is not known, so it is not kept once its message is gone.
    #[tokio::test]
    async fn a_preview_from_nobody_known_is_not_kept() {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        two_unread_rooms(&server, &loom).await;
        let id = matrix_sdk::ruma::room_id!("!mixed:loom.test");
        let room = client.get_room(id).unwrap();
        let spaces = crate::Spaces::default();
        let none = Default::default();
        let read = async |before: Option<crate::Before<'_>>| {
            let (muted, hidden) = Default::default();
            crate::summarize_in(
                &room,
                &serde_json::Value::Null,
                &spaces,
                &muted,
                &hidden,
                &loom.unread,
                before,
            )
            .await
        };
        let (mut row, _) = read(None).await;
        row.last_message = Some("hi".to_owned());
        client
            .event_cache()
            .unwrap()
            .clear_all_rooms()
            .await
            .unwrap();
        emptied(&client, id).await;
        room.update_and_save_room_info(|mut info| {
            info.set_latest_event(Default::default());
            (info, Default::default())
        })
        .await
        .unwrap();
        let of = crate::Previewed {
            id: Some("$m3".to_owned()),
            edited: None,
        };
        for (sender, kept) in [(Some("@friend:loom.test"), Some("hi")), (None, None)] {
            row.last_sender = sender.map(ToOwned::to_owned);
            let before = crate::Before {
                row: &row,
                of: &of,
                rewritten: &none,
            };
            assert_eq!(read(Some(before)).await.0.last_message.as_deref(), kept);
        }
    }

    /// A sync that leaves some of a room out may have left out that its
    /// newest message was deleted. That room's preview goes and is fetched
    /// again, and the others stay.
    #[tokio::test]
    async fn a_preview_does_not_outlive_a_gap_in_its_room() {
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let friend = "@friend:loom.test";
        let message = |id: &str, ts: u64, body: &str| {
            let mut event = text_event(id, friend, ts);
            event["content"]["body"] = json!(body);
            json!({"timeline": {"events": [event]}})
        };
        let (busy, quiet) = ("!busy:loom.test", "!quiet:loom.test");
        let body = json!({"next_batch": "one", "rooms": {"join": {
            busy: message("$b", 13, "the code is 1234"),
            quiet: message("$q", 12, "see you there"),
        }}});
        let _messages = Mock::given(path_regex("/messages$"))
            .respond_with(ResponseTemplate::new(500))
            .mount_as_scoped(server.server())
            .await;
        push(&server, &loom, body).await;
        // Both have been filled before.
        let (tx, mut rows) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |all| {
            let row = |r: crate::RoomSummary| (r.id, r.last_message);
            let _ = tx.send(all.into_iter().map(row).collect::<Vec<_>>());
        })
        .await
        .unwrap();
        let mut until = async |want: [Option<&str>; 2]| {
            let mut last = vec![];
            let wait = std::time::Duration::from_secs(5);
            tokio::time::timeout(wait, async {
                loop {
                    last = rows.recv().await.unwrap();
                    let of = |id| last.iter().find(|r| r.0 == id).and_then(|r| r.1.as_deref());
                    if [of(busy), of(quiet)] == want {
                        break;
                    }
                }
            })
            .await
            .unwrap_or_else(|_| panic!("never {want:?}, last {last:?}"));
        };
        until([Some("the code is 1234"), Some("see you there")]).await;
        let done = |id: &str| (id.try_into().unwrap(), 0);
        loom.fill.lock().unwrap().completed = [done(busy), done(quiet)].into();
        // The other room is forgotten just before, for its own reasons.
        client
            .event_cache()
            .unwrap()
            .clear_all_rooms()
            .await
            .unwrap();
        Mock::given(path_regex("busy.*/messages$"))
            .respond_with(
                ResponseTemplate::new(200).set_body_json(
                    json!({"start": "gap", "chunk": [text_event("$a", friend, 11)]}),
                ),
            )
            .with_priority(1)
            .expect(1)
            .mount(server.server())
            .await;
        let body = json!({"next_batch": "two", "rooms": {"join": {
            busy: {"timeline": {"limited": true, "prev_batch": "gap", "events": []}},
            quiet: {"ephemeral": {"events": []}},
        }}});
        push(&server, &loom, body).await;
        until([None, Some("see you there")]).await;
        // Nobody asks for it.
        until([Some("hi"), Some("see you there")]).await;
        loom.stop().await;
    }

    /// After a change of the ignore list the SDK has none of a room's
    /// messages, and the next thing in it that is no message leaves its row
    /// with nothing to say. Its newest message is fetched then, by itself
    /// and once.
    #[tokio::test]
    async fn a_preview_lost_after_ignoring_someone_is_fetched_by_itself() {
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        two_unread_rooms(&server, &loom).await;
        let mixed = "!mixed:loom.test";
        let id = matrix_sdk::ruma::room_id!("!mixed:loom.test");
        Mock::given(path_regex("mixed.*/messages$"))
            .respond_with(
                ResponseTemplate::new(200).set_body_json(json!({"start": "a",
                "chunk": [text_event("$m3", "@friend:loom.test", 13)]})),
            )
            .expect(1)
            .mount(server.server())
            .await;
        let (tx, mut rows) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |all| {
            let row = all.into_iter().find(|r| r.id == mixed);
            let _ = tx.send(row.and_then(|r| r.last_message));
        })
        .await
        .unwrap();
        // It was filled before, as every room is.
        loom.fill.lock().unwrap().completed = [(id.to_owned(), 0)].into();
        let wait = std::time::Duration::from_secs(5);
        let mut until = async |want: Option<&str>| {
            tokio::time::timeout(wait, async {
                while rows.recv().await.unwrap().as_deref() != want {}
            })
            .await
            .unwrap_or_else(|_| panic!("the row never said {want:?}"));
        };
        until(Some("hi")).await;
        let event = json!({"type": LoomClient::IGNORED, "content": ignore_list(&[PEST])});
        let body = json!({"next_batch": "two", "account_data": {"events": [event]}});
        push(&server, &loom, body).await;
        emptied(&client, id).await;
        let topic = |n: u64| {
            json!({"next_batch": format!("topic{n}"), "rooms": {"join": {mixed: {"timeline": {"prev_batch": "older", "events": [
                {"type": "m.room.topic", "state_key": "", "sender": "@friend:loom.test",
                    "event_id": format!("$t{n}"), "origin_server_ts": 20 + n,
                    "content": {"topic": format!("{n}")}}]}}}}})
        };
        push(&server, &loom, topic(1)).await;
        until(None).await;
        until(Some("hi")).await;
        push(&server, &loom, topic(2)).await;
        until(Some("hi")).await;
        loom.stop().await;
    }

    /// A lost preview that cannot be fetched is asked for once more, when a
    /// later sync says the server is there, and not over and over.
    #[tokio::test]
    async fn a_lost_preview_that_could_not_be_fetched_is_asked_for_once_more() {
        use std::time::Duration;
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        for back in [true, false] {
            let server = crate::tests::own_server().await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client.clone(), std::env::temp_dir());
            two_unread_rooms(&server, &loom).await;
            let mixed = "!mixed:loom.test";
            let refused = ResponseTemplate::new(400)
                .set_body_json(json!({"errcode": "M_UNKNOWN", "error": "no"}));
            let failing = Mock::given(path_regex("mixed.*/messages$"))
                .respond_with(refused)
                .mount_as_scoped(server.server())
                .await;
            let (tx, mut rows) = tokio::sync::mpsc::unbounded_channel();
            loom.subscribe_rooms(move |all| {
                let row = all.into_iter().find(|r| r.id == mixed);
                let _ = tx.send(row.and_then(|r| r.last_message));
            })
            .await
            .unwrap();
            let wait = Duration::from_secs(5);
            let mut until = async |want: Option<&str>| {
                tokio::time::timeout(wait, async {
                    while rows.recv().await.unwrap().as_deref() != want {}
                })
                .await
                .unwrap_or_else(|_| panic!("the row never said {want:?}"));
            };
            let asked = async || {
                let all = server.server().received_requests().await.unwrap();
                all.iter()
                    .filter(|r| r.url.path().ends_with("/messages"))
                    .count()
            };
            until(Some("hi")).await;
            let body = json!({"next_batch": "two", "rooms": {"join": {mixed:
                {"timeline": {"limited": true, "prev_batch": "gap", "events": []}}}}});
            push(&server, &loom, body).await;
            until(None).await;
            tokio::time::timeout(wait, async {
                while loom.fill.lock().unwrap().failed_at.is_empty() {
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            })
            .await
            .unwrap();
            assert_eq!(asked().await, 1);
            // No sync, no other try.
            tokio::time::sleep(Duration::from_millis(100)).await;
            assert_eq!(asked().await, 1);
            if back {
                drop(failing);
                Mock::given(path_regex("mixed.*/messages$"))
                    .respond_with(
                        ResponseTemplate::new(200).set_body_json(json!({"start": "gap",
                        "chunk": [text_event("$m3", "@friend:loom.test", 13)]})),
                    )
                    .mount(server.server())
                    .await;
                loom.note_synced();
                until(Some("hi")).await;
            } else {
                for _ in 0..3 {
                    loom.fail();
                    tokio::time::sleep(Duration::from_millis(50)).await;
                    loom.note_synced();
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                assert_eq!(asked().await, 2);
            }
            loom.stop().await;
        }
    }

    /// Waits until the SDK has none of the room's messages.
    async fn emptied(client: &matrix_sdk::Client, room: &matrix_sdk::ruma::RoomId) {
        let caches = client.event_cache().unwrap();
        let (cache, _keep) = caches.room(room).await.unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(5), async {
            while !cache.events().await.unwrap().is_empty() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("the room's messages were never forgotten");
    }

    /// Loom counts an ignored person's unread messages by the SDK's own
    /// rules, or taking them off the SDK's number would leave some or take
    /// other people's.
    #[tokio::test]
    async fn an_ignored_persons_messages_are_counted_as_the_sdk_counts_them() {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let friend = "@friend:loom.test";
        let event = |id: &str, kind: &str, content: serde_json::Value| {
            json!({"type": kind, "sender": PEST, "event_id": id,
                "origin_server_ts": 5, "content": content})
        };
        let edit = json!({"msgtype": "m.text", "body": "* hi", "m.new_content":
            {"msgtype": "m.text", "body": "hi"},
            "m.relates_to": {"rel_type": "m.replace", "event_id": "$k1"}});
        let reaction =
            json!({"m.relates_to": {"rel_type": "m.annotation", "event_id": "$k1", "key": "+1"}});
        let mut deleted = event("$k6", "m.room.message", json!({}));
        deleted["unsigned"] = json!({"redacted_because": event("$k7", "m.room.redaction",
            json!({"redacts": "$k6"}))});
        let mut topic = event("$k9", "m.room.topic", json!({"topic": "coins"}));
        topic["state_key"] = json!("");
        let poll = json!({"org.matrix.msc3381.poll.start": {
            "question": {"org.matrix.msc1767.text": "Coins?"},
            "answers": [{"id": "y", "org.matrix.msc1767.text": "Yes"}]}});
        let sticker = json!({"body": "coin", "info": {}, "url": "mxc://loom.test/coin"});
        let secret = json!({"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "coin",
            "session_id": "coin", "sender_key": "coin", "device_id": "COIN"});
        let receipt = json!({"type": "m.receipt", "content": {
            "$s2": {"m.read": {me.as_str(): {"ts": 7}}}}});
        let body = json!({"next_batch": "one", "rooms": {"join": {
            "!kinds:loom.test": {"timeline": {"events": [
                text_event("$k1", PEST, 1),
                event("$k2", "m.sticker", sticker),
                event("$k3", "org.matrix.msc3381.poll.start", poll),
                event("$k4", "m.room.encrypted", secret),
                event("$k5", "m.room.message", edit),
                deleted,
                event("$k8", "m.reaction", reaction),
                topic,
            ]}},
            // Read up to what this account wrote itself.
            "!own:loom.test": {"timeline": {"events": [
                text_event("$o1", PEST, 1), text_event("$o2", &me, 2),
                text_event("$o3", PEST, 3), text_event("$o4", friend, 4),
            ]}},
            // Read up to a message by someone else.
            "!seen:loom.test": {"ephemeral": {"events": [receipt]}, "timeline": {"events": [
                text_event("$s1", PEST, 1), text_event("$s2", friend, 2),
                text_event("$s3", friend, 3), text_event("$s4", PEST, 4),
            ]}},
        }}});
        push(&server, &loom, body).await;
        let mut rows = unread_counts(&loom).await;
        shows(&mut rows, &[("kinds", 4), ("own", 2), ("seen", 2)]).await;
        for room in client.joined_rooms() {
            let sdk = room.num_unread_messages();
            assert_eq!(
                sdk,
                if room.room_id() == "!kinds:loom.test" {
                    4
                } else {
                    2
                }
            );
        }
        LoomClient::replace_ignored(&loom.ignored, &ignore_list(&[PEST]));
        shows(&mut rows, &[("kinds", 0), ("own", 1), ("seen", 1)]).await;
        loom.stop().await;
    }

    /// A push brought the list another device changed while no room list was
    /// open, so nothing here knows whose the unread messages were. The fill
    /// asks for the newest ones, which the server gives without the ignored
    /// person's, and the SDK counts again.
    #[tokio::test]
    async fn an_unread_count_nothing_explains_is_counted_again() {
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        two_unread_rooms(&server, &loom).await;
        let (cache, _keep) = client
            .event_cache()
            .unwrap()
            .room(matrix_sdk::ruma::room_id!("!mixed:loom.test"))
            .await
            .unwrap();
        let mixed = loom.room("!mixed:loom.test").unwrap();
        let wait = std::time::Duration::from_secs(5);
        tokio::time::timeout(wait, async {
            while mixed.num_unread_messages() != 3 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        let event = json!({"type": LoomClient::IGNORED, "content": ignore_list(&[PEST])});
        let body = json!({"next_batch": "two", "account_data": {"events": [event]}});
        push(&server, &loom, body).await;
        tokio::time::timeout(wait, async {
            while !cache.events().await.unwrap().is_empty() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        for (room, chunk) in [
            ("pesky", json!([])),
            (
                "mixed",
                json!([
                    text_event("$m3", "@friend:loom.test", 13),
                    text_event("$m1", "@friend:loom.test", 11)
                ]),
            ),
        ] {
            Mock::given(path_regex(format!("{room}.*/messages$")))
                .respond_with(
                    ResponseTemplate::new(200).set_body_json(json!({"start": "a", "chunk": chunk})),
                )
                .expect(1)
                .mount(server.server())
                .await;
        }
        let mut rows = unread_counts(&loom).await;
        loom.fill_previews().await;
        shows(&mut rows, &[("pesky", 0), ("mixed", 2)]).await;
        // It is known now: nothing is asked for again.
        loom.fill_previews().await;
        loom.stop().await;
    }

    /// Each change of the ignore list can leave a count nothing explains, in
    /// a room that was filled before as well. Such a room is asked for once
    /// for each change, and no other room is.
    #[tokio::test]
    async fn an_unread_count_is_counted_again_after_every_change_of_the_ignore_list() {
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        two_unread_rooms(&server, &loom).await;
        let friend = "@friend:loom.test";
        let mixed = loom.room("!mixed:loom.test").unwrap();
        let wait = std::time::Duration::from_secs(5);
        let counts = async |want: u64| {
            tokio::time::timeout(wait, async {
                while mixed.num_unread_messages() != want {
                    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
                }
            })
            .await
            .unwrap_or_else(|_| panic!("{} is not {want}", mixed.num_unread_messages()));
        };
        let asked = async || {
            let all = server.server().received_requests().await.unwrap();
            let rooms = all.iter().filter(|r| r.url.path().ends_with("/messages"));
            let mut rooms: Vec<_> = rooms
                .map(|r| r.url.path().contains("mixed"))
                .map(|mixed| if mixed { "mixed" } else { "pesky" })
                .collect();
            rooms.sort_unstable();
            rooms
        };
        counts(3).await;
        let left = json!([text_event("$m3", friend, 13), text_event("$m1", friend, 11)]);
        for (batch, users, chunk, want, requests) in [
            ("two", vec![PEST], left, 2, vec!["mixed", "pesky"]),
            // Nothing is unread in "pesky" any more.
            (
                "three",
                vec![PEST, friend],
                json!([]),
                0,
                vec!["mixed", "mixed", "pesky"],
            ),
        ] {
            let event = json!({"type": LoomClient::IGNORED, "content": ignore_list(&users)});
            let body = json!({"next_batch": batch, "account_data": {"events": [event]}});
            push(&server, &loom, body).await;
            let id = matrix_sdk::ruma::room_id!("!mixed:loom.test");
            let (cache, _keep) = client.event_cache().unwrap().room(id).await.unwrap();
            tokio::time::timeout(wait, async {
                while !cache.events().await.unwrap().is_empty() {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            let answer = |chunk| {
                ResponseTemplate::new(200).set_body_json(json!({"start": "a", "chunk": chunk}))
            };
            let _mixed = Mock::given(path_regex("mixed.*/messages$"))
                .respond_with(answer(chunk))
                .mount_as_scoped(server.server())
                .await;
            let _pesky = Mock::given(path_regex("pesky.*/messages$"))
                .respond_with(answer(json!([])))
                .mount_as_scoped(server.server())
                .await;
            loom.fill_previews().await;
            assert_eq!(asked().await, requests);
            counts(want).await;
            loom.fill_previews().await;
            assert_eq!(asked().await, requests, "once is enough");
        }
        loom.stop().await;
    }

    #[tokio::test]
    /// Other people's events carry what an ignored person said and did: the
    /// message a reply quotes, and reactions (#252). Neither shows while
    /// they are ignored, and both come back after.
    async fn an_ignored_persons_words_and_reactions_leave_other_peoples_messages() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!lounge:loom.test");
        let (pest, friend, dana) = ("@pest:loom.test", "@friend:loom.test", "@dana:loom.test");
        let event = |id: &str, sender: &str, kind: &str, content: serde_json::Value| {
            json!({"type":kind,"sender":sender,"event_id":id,
                "origin_server_ts":1_700_000_000_000u64,"content":content})
        };
        let text = |id: &str, sender: &str, body: &str, reply: Option<&str>| {
            let mut content = json!({"msgtype":"m.text","body":body});
            if let Some(to) = reply {
                content["m.relates_to"] = json!({"m.in_reply_to":{"event_id":to}});
            }
            event(id, sender, "m.room.message", content)
        };
        let react = |id: &str, sender: &str, to: &str, key: &str| {
            let relation = json!({"rel_type":"m.annotation","event_id":to,"key":key});
            event(id, sender, "m.reaction", json!({"m.relates_to":relation}))
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch":"one","rooms":{"join":{room.as_str():{"timeline":{"events":[
                    text("$a", pest, "buy my coins", None),
                    event("$p", pest, "m.room.message", json!({"msgtype":"m.image",
                        "body":"coins.png","url":"mxc://loom.test/coins"})),
                    text("$b", friend, "no thanks", Some("$a")),
                    text("$c", friend, "nice chart", Some("$p")),
                    text("$d", dana, "to friend", Some("$b")),
                    text("$e", friend, "lunch?", None),
                    react("$r1", pest, "$e", "no"),
                    react("$r2", dana, "$e", "yes"),
                    react("$r3", pest, "$e", "yes"),
                ]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();

        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_timeline(room.as_str(), move |items| {
            let _ = tx.send(items);
        })
        .await
        .unwrap();
        // (body, quote: (event, sender, body, has media), reactions by key)
        type Shown = Vec<(
            String,
            Option<(String, Option<String>, Option<String>, bool)>,
            Vec<(String, Vec<String>)>,
        )>;
        let shown = |items: Vec<crate::TimelineEntry>| -> Shown {
            items
                .into_iter()
                .map(|i| {
                    let mut reactions: Vec<_> = i.reactions.into_iter().collect();
                    reactions.sort();
                    let quote = i.reply.map(|q| {
                        assert!(q.sender.is_some() || q.sender_name.is_none());
                        (q.event_id, q.sender, q.body, q.media.is_some())
                    });
                    (i.body, quote, reactions)
                })
                .collect()
        };
        let mut until = async |want: &Shown| {
            let mut last = Shown::new();
            let found = tokio::time::timeout(Duration::from_secs(5), async {
                while let Some(items) = rx.recv().await {
                    last = shown(items);
                    if last == *want {
                        return;
                    }
                }
                panic!("timeline stopped");
            })
            .await;
            assert!(found.is_ok(), "showed {last:#?}\nnever {want:#?}");
        };
        let s = str::to_owned;
        let quote = |id: &str, sender: &str, body: &str, media: bool| {
            Some((s(id), Some(s(sender)), Some(s(body)), media))
        };
        let unavailable = |id: &str| Some((s(id), None, None, false));
        let everything: Shown = vec![
            (s("buy my coins"), None, vec![]),
            (s("coins.png"), None, vec![]),
            (
                s("no thanks"),
                quote("$a", pest, "buy my coins", false),
                vec![],
            ),
            (s("nice chart"), quote("$p", pest, "Photo", true), vec![]),
            (
                s("to friend"),
                quote("$b", friend, "no thanks", false),
                vec![],
            ),
            (
                s("lunch?"),
                None,
                vec![(s("no"), vec![s(pest)]), (s("yes"), vec![s(dana), s(pest)])],
            ),
        ];
        until(&everything).await;

        // Their own messages go; a reply to one keeps its quote's place, as
        // for an original the timeline does not have, and their reactions
        // are neither counted nor named.
        let muted = json!({"ignored_users":{pest:{}}});
        LoomClient::replace_ignored(&loom.ignored, &muted);
        until(&vec![
            (s("no thanks"), unavailable("$a"), vec![]),
            (s("nice chart"), unavailable("$p"), vec![]),
            (
                s("to friend"),
                quote("$b", friend, "no thanks", false),
                vec![],
            ),
            (s("lunch?"), None, vec![(s("yes"), vec![s(dana)])]),
        ])
        .await;

        LoomClient::replace_ignored(&loom.ignored, &json!({}));
        until(&everything).await;
        loom.stop().await;
    }

    #[test]
    /// An ignored person is not among those who have read a message, and
    /// this account's own quote, reaction and receipt always stay.
    fn an_ignored_reader_is_not_named_and_this_account_always_is() {
        let entry = |sender: &str| crate::TimelineEntry {
            id: "1".into(),
            sender: sender.into(),
            sender_name: None,
            sender_avatar: None,
            body: "lunch?".into(),
            ts: 1,
            written: None,
            is_own: sender == "@me:loom.test",
            kind: "text".into(),
            send_state: None,
            event_id: Some("$e".into()),
            reply_to: Some("$a".into()),
            edited: false,
            mentions_me: false,
            reactions: [(
                "yes".to_owned(),
                vec!["@pest:loom.test".to_owned(), "@me:loom.test".to_owned()],
            )]
            .into(),
            my_reactions: vec!["yes".into()],
            reaction_states: Default::default(),
            reaction_bridge: Default::default(),
            tapbacks: Default::default(),
            delivery: None,
            bridge_status: None,
            edit_status: None,
            redaction_status: None,
            read_by: vec!["@pest:loom.test".into(), "@me:loom.test".into()],
            read_receipts: ["@pest:loom.test", "@me:loom.test", "@dana:loom.test"]
                .map(|u| crate::ReadReceipt {
                    user_id: u.into(),
                    ts: Some(2),
                })
                .into(),
            media: None,
            reply: Some(crate::ReplyQuote {
                event_id: "$a".into(),
                sender: Some("@me:loom.test".into()),
                sender_name: Some("Me".into()),
                body: Some("mine".into()),
                media: None,
            }),
            thread_root: None,
            thread: None,
            geo_uri: None,
            html: None,
            poll: Some(crate::Poll {
                question: "Where for lunch?".into(),
                answers: vec![crate::PollAnswer {
                    id: "soup".into(),
                    text: "Soup".into(),
                    voters: vec!["@pest:loom.test".into(), "@me:loom.test".into()],
                    mine: true,
                }],
                max_selections: 1,
                revealed: true,
                ended: false,
            }),
        };
        // A list another client wrote may name this account.
        let muted = ["@pest:loom.test", "@me:loom.test"]
            .map(str::to_owned)
            .into();
        let hidden = ["$gone".to_owned()].into();
        let mut gone = entry("@dana:loom.test");
        gone.event_id = Some("$gone".into());
        let shown = crate::shown(
            [
                entry("@pest:loom.test"),
                entry("@dana:loom.test"),
                entry("@me:loom.test"),
                gone,
            ]
            .into_iter(),
            &hidden,
            &muted,
            "@me:loom.test",
        );
        assert_eq!(
            shown.iter().map(|e| e.sender.as_str()).collect::<Vec<_>>(),
            ["@dana:loom.test", "@me:loom.test"]
        );
        for e in shown {
            assert_eq!(e.reactions["yes"], ["@me:loom.test"]);
            assert_eq!(e.read_by, ["@me:loom.test"]);
            assert_eq!(e.poll.unwrap().answers[0].voters, ["@me:loom.test"]);
            assert_eq!(
                e.read_receipts
                    .iter()
                    .map(|r| r.user_id.as_str())
                    .collect::<Vec<_>>(),
                ["@me:loom.test", "@dana:loom.test"]
            );
            let quote = e.reply.unwrap();
            assert_eq!(quote.sender_name.as_deref(), Some("Me"));
            assert_eq!(quote.body.as_deref(), Some("mine"));
        }
    }

    #[tokio::test]
    /// An ignored person is not shown typing.
    async fn an_ignored_person_is_not_shown_typing() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!lounge:loom.test");
        let joined = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch":"one","rooms":{"join":{room.as_str():{}}}}),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(joined);
        LoomClient::replace_ignored(
            &loom.ignored,
            &json!({"ignored_users":{"@pest:loom.test":{}}}),
        );
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_typing(room.as_str(), move |typers| {
            let _ = tx.send(typers.into_iter().map(|t| t.user_id).collect::<Vec<_>>());
            true
        })
        .await
        .unwrap();
        assert!(rx.recv().await.unwrap().is_empty());
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch":"two","rooms":{"join":{room.as_str():{"ephemeral":{"events":[
                    {"type":"m.typing","content":{"user_ids":["@pest:loom.test","@friend:loom.test"]}},
                ]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let typing = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(typing, ["@friend:loom.test"]);
        loom.stop().await;
    }

    #[tokio::test]
    /// Nothing an ignored person sends notifies: not a push that reaches
    /// the device, and not a message synced while the app is open.
    async fn an_ignored_persons_message_does_not_notify() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use wiremock::{
            Mock, Request, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        LoomClient::replace_ignored(
            &loom.ignored,
            &json!({"ignored_users":{"@pest:loom.test":{}}}),
        );
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_notifications(move |_, event, _| {
            let _ = tx.send(event);
        })
        .await;
        let now = u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0);
        let msg = move |id: &str, sender: &str| {
            json!({"type":"m.room.message","event_id":id,"sender":sender,"room_id":"!lounge:loom.test",
                "origin_server_ts":now + 5000,"content":{"msgtype":"m.text","body":id}})
        };
        let own = json!({"type":"m.room.member","state_key":me,"sender":me,"event_id":"$own",
            "origin_server_ts":1,"content":{"membership":"join"}});
        let rules = json!({"type":"m.push_rules","content":{"global":{
            "underride":[{"rule_id":".m.rule.message","default":true,"enabled":true,"actions":["notify"],
                "conditions":[{"kind":"event_match","key":"type","pattern":"m.room.message"}]}],
        }}});
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch":"one","account_data":{"events":[rules]},
                    "rooms":{"join":{"!lounge:loom.test":{"state":{"events":[own]},"timeline":{"events":[
                        msg("$coins", "@pest:loom.test"),
                        msg("$lunch", "@friend:loom.test"),
                    ]}}}}}),
            )
            .mount()
            .await;
        Mock::given(method("GET"))
            .and(path_regex(".*/rooms/.*/event/.*"))
            .respond_with(move |request: &Request| {
                let pest = request.url.path().contains("coins");
                ResponseTemplate::new(200).set_body_json(if pest {
                    msg("$coins", "@pest:loom.test")
                } else {
                    msg("$lunch", "@friend:loom.test")
                })
            })
            .mount(server.server())
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let mut got = Vec::new();
        while let Ok(Some(event)) =
            tokio::time::timeout(std::time::Duration::from_millis(500), rx.recv()).await
        {
            got.push(event);
        }
        assert_eq!(got, ["$lunch"]);
        // A push for each reaches the device: only the friend's is shown.
        assert!(matches!(
            loom.notification("!lounge:loom.test", "$lunch")
                .await
                .unwrap(),
            crate::actions::PushResult::Message { .. }
        ));
        assert!(matches!(
            loom.notification("!lounge:loom.test", "$coins")
                .await
                .unwrap(),
            crate::actions::PushResult::Filtered
        ));
        loom.stop().await;
    }
}
