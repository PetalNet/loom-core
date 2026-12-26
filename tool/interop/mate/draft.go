package main

// Message drafts as docs/draft-sync-msc.md describes them. Written from that
// document alone, without a look at Loom's code, to find out whether the
// document is enough to implement them.

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"time"

	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/hkdf"
)

const (
	draftType  = "dev.petalnet.draft"
	draftAlgo  = "dev.petalnet.draft.v1.xchacha20-poly1305"
	draftBlock = 256
	draftMost  = 32768
	maxTime    = 8640000000000000
	century    = 36500 * 24 * 60 * 60 * 1000
)

var errNoDraft = errors.New("no draft")

type sealedDraft struct {
	Algorithm  string `json:"algorithm"`
	KeyID      string `json:"key_id"`
	Nonce      string `json:"nonce"`
	Ciphertext string `json:"ciphertext"`
}

type draft struct {
	Body      *string         `json:"body"`
	RelatesTo *draftRelatesTo `json:"m.relates_to,omitempty"`
	Replaces  *int64          `json:"replaces,omitempty"`
	TS        *int64          `json:"ts"`
}

type draftRelatesTo struct {
	InReplyTo struct {
		EventID string `json:"event_id"`
	} `json:"m.in_reply_to"`
}

// draftKey is what a verified device derives from the self-signing key.
type draftKey struct {
	key   []byte
	keyID string
}

func newDraftKey(seed, public string) (*draftKey, error) {
	raw, err := base64.RawStdEncoding.DecodeString(strings.TrimRight(seed, "="))
	if err != nil || len(raw) != 32 {
		return nil, fmt.Errorf("the self-signing key is not 32 bytes of base64")
	}
	key := make([]byte, 32)
	if _, err = io.ReadFull(hkdf.New(sha256.New, raw, []byte(draftType), []byte(draftAlgo)), key); err != nil {
		return nil, err
	}
	return &draftKey{key, public}, nil
}

func (k *draftKey) bound(user, room string) []byte {
	return []byte(strings.Join([]string{draftType, draftAlgo, k.keyID, user, room}, "\n"))
}

func (k *draftKey) seal(d draft, user, room string) (*sealedDraft, error) {
	// Go writes <, > and & as escapes unless told not to. Either is the
	// same JSON.
	plain, err := json.Marshal(d)
	if err != nil {
		return nil, err
	}
	if short := len(plain) % draftBlock; short != 0 {
		plain = append(plain, bytes.Repeat([]byte(" "), draftBlock-short)...)
	}
	if len(plain) > draftMost {
		return nil, fmt.Errorf("the draft is too long")
	}
	aead, err := chacha20poly1305.NewX(k.key)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err = rand.Read(nonce); err != nil {
		return nil, err
	}
	return &sealedDraft{
		Algorithm:  draftAlgo,
		KeyID:      k.keyID,
		Nonce:      base64.RawStdEncoding.EncodeToString(nonce),
		Ciphertext: base64.RawStdEncoding.EncodeToString(aead.Seal(nil, nonce, plain, k.bound(user, room))),
	}, nil
}

func (k *draftKey) open(content []byte, user, room string) (*draft, error) {
	var s sealedDraft
	if err := json.Unmarshal(content, &s); err != nil {
		return nil, fmt.Errorf("%w: %w", errNoDraft, err)
	}
	if s.Algorithm != draftAlgo || s.KeyID != k.keyID {
		return nil, fmt.Errorf("%w: another algorithm or key", errNoDraft)
	}
	nonce, err := base64.RawStdEncoding.DecodeString(s.Nonce)
	if err != nil || len(nonce) != chacha20poly1305.NonceSizeX {
		return nil, fmt.Errorf("%w: bad nonce", errNoDraft)
	}
	sealed, err := base64.RawStdEncoding.DecodeString(s.Ciphertext)
	if err != nil {
		return nil, fmt.Errorf("%w: bad ciphertext", errNoDraft)
	}
	aead, err := chacha20poly1305.NewX(k.key)
	if err != nil {
		return nil, err
	}
	plain, err := aead.Open(nil, nonce, sealed, k.bound(user, room))
	if err != nil {
		return nil, fmt.Errorf("%w: %w", errNoDraft, err)
	}
	if len(plain)%draftBlock != 0 {
		return nil, fmt.Errorf("not padded as the document says: %d bytes", len(plain))
	}
	var d draft
	if err = json.Unmarshal(plain, &d); err != nil {
		return nil, fmt.Errorf("%w: %w", errNoDraft, err)
	}
	if d.Body == nil || d.TS == nil || *d.TS < 0 || *d.TS > maxTime ||
		*d.TS > time.Now().UnixMilli()+century {
		return nil, fmt.Errorf("%w: a required field is missing or out of range", errNoDraft)
	}
	return &d, nil
}
