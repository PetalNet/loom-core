// Command mate is the other side of Loom's interop checks: a Matrix client on
// mautrix-go, whose encryption is goolm, written in Go. It shares no code with
// matrix-rust-sdk.
//
// It reads one JSON request per line, {"id":1,"do":"login",...}, and answers
// each with {"id":1,"ok":...} or {"id":1,"error":"..."}. One process holds any
// number of signed-in devices, told apart by "who". Everything is kept in
// memory and gone when the process ends.
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"slices"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"maunium.net/go/mautrix"
	"maunium.net/go/mautrix/crypto"
	"maunium.net/go/mautrix/crypto/attachment"
	"maunium.net/go/mautrix/crypto/cryptohelper"
	"maunium.net/go/mautrix/crypto/verificationhelper"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"
)

type request struct {
	ID       int64           `json:"id"`
	Do       string          `json:"do"`
	Who      string          `json:"who"`
	Server   string          `json:"server"`
	User     string          `json:"user"`
	Password string          `json:"password"`
	Secret   string          `json:"secret"`
	Room     string          `json:"room"`
	Type     string          `json:"type"`
	Content  json.RawMessage `json:"content"`
	Flow     string          `json:"flow"`
	Data     string          `json:"data"`
	Body     string          `json:"body"`
	Reply    string          `json:"reply"`
	URL      string          `json:"url"`
}

// device is one signed-in device.
type device struct {
	client *mautrix.Client
	helper *cryptohelper.CryptoHelper
	verify *verificationhelper.VerificationHelper
	key    *draftKey

	lock   sync.Mutex
	order  []id.EventID
	events map[id.EventID]json.RawMessage
	failed map[id.EventID]string
	flows  map[id.VerificationTransactionID]*flow
	seen   map[id.RoomID]int64
}

// flow is a verification, as the callbacks tell of it.
type flow struct {
	State  string   `json:"state"`
	From   string   `json:"from,omitempty"`
	Device string   `json:"device,omitempty"`
	Emoji  []string `json:"emoji,omitempty"`
	Why    string   `json:"why,omitempty"`
}

func (d *device) note(txn id.VerificationTransactionID, change func(*flow)) {
	d.lock.Lock()
	defer d.lock.Unlock()
	f := d.flows[txn]
	if f == nil {
		f = &flow{}
		d.flows[txn] = f
	}
	change(f)
}

func (d *device) VerificationRequested(_ context.Context, txn id.VerificationTransactionID, from id.UserID, dev id.DeviceID) {
	d.note(txn, func(f *flow) { f.State, f.From, f.Device = "incoming", from.String(), dev.String() })
}

func (d *device) VerificationReady(_ context.Context, txn id.VerificationTransactionID, dev id.DeviceID, _, _ bool, _ *verificationhelper.QRCode) {
	d.note(txn, func(f *flow) { f.State, f.Device = "ready", dev.String() })
}

func (d *device) VerificationCancelled(_ context.Context, txn id.VerificationTransactionID, code event.VerificationCancelCode, reason string) {
	d.note(txn, func(f *flow) { f.State, f.Why = "cancelled", fmt.Sprintf("%s: %s", code, reason) })
}

func (d *device) VerificationDone(_ context.Context, txn id.VerificationTransactionID, _ event.VerificationMethod) {
	d.note(txn, func(f *flow) { f.State = "done" })
}

func (d *device) ShowSAS(_ context.Context, txn id.VerificationTransactionID, emoji []rune, _ []string, _ []int) {
	d.note(txn, func(f *flow) {
		f.State, f.Emoji = "sas", nil
		for _, e := range emoji {
			f.Emoji = append(f.Emoji, string(e))
		}
	})
}

// keep holds on to an event, the decrypted one in the place of its encrypted
// self.
func (d *device) keep(_ context.Context, evt *event.Event) {
	if evt.ID == "" || evt.RoomID == "" {
		return
	}
	decrypted := evt.Mautrix.EventSource&event.SourceDecrypted != 0
	raw, err := json.Marshal(map[string]any{
		"event_id": evt.ID, "room_id": evt.RoomID, "sender": evt.Sender, "type": evt.Type.Type,
		"state_key": evt.StateKey, "origin_server_ts": evt.Timestamp, "decrypted": decrypted,
		"content": evt.Content.VeryRaw, "redacts": evt.Redacts,
	})
	if err != nil {
		return
	}
	d.lock.Lock()
	defer d.lock.Unlock()
	if _, known := d.events[evt.ID]; !known {
		d.order = append(d.order, evt.ID)
	} else if !decrypted {
		return
	}
	d.events[evt.ID] = raw
}

// register makes an account as Synapse's register_new_matrix_user does, with
// the server's shared secret. The answer has its first device's token.
func register(ctx context.Context, r *request) (map[string]any, error) {
	ask := func(method string, body any) (map[string]any, error) {
		raw, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		req, err := http.NewRequestWithContext(ctx, method, r.Server+"/_synapse/admin/v1/register", bytes.NewReader(raw))
		if err != nil {
			return nil, err
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			return nil, err
		}
		defer resp.Body.Close()
		var answer map[string]any
		if err = json.NewDecoder(resp.Body).Decode(&answer); err != nil {
			return nil, err
		}
		if resp.StatusCode != http.StatusOK {
			return nil, fmt.Errorf("register: %s %v", resp.Status, answer["error"])
		}
		return answer, nil
	}
	first, err := ask(http.MethodGet, nil)
	if err != nil {
		return nil, err
	}
	nonce, _ := first["nonce"].(string)
	mac := hmac.New(sha1.New, []byte(r.Secret))
	fmt.Fprintf(mac, "%s\x00%s\x00%s\x00notadmin", nonce, r.User, r.Password)
	return ask(http.MethodPost, map[string]any{
		"nonce": nonce, "username": r.User, "password": r.Password, "admin": false,
		"mac": hex.EncodeToString(mac.Sum(nil)),
	})
}

func login(ctx context.Context, r *request) (*device, error) {
	client, err := mautrix.NewClient(r.Server, "", "")
	if err != nil {
		return nil, err
	}
	client.Log = zerolog.New(os.Stderr).Level(zerolog.WarnLevel).With().Str("who", r.Who).Logger()
	client.StateStore = mautrix.NewMemoryStateStore()
	if _, err = client.Login(ctx, &mautrix.ReqLogin{
		Type:                     mautrix.AuthTypePassword,
		Identifier:               mautrix.UserIdentifier{Type: mautrix.IdentifierTypeUser, User: r.User},
		Password:                 r.Password,
		InitialDeviceDisplayName: "mautrix-go",
		StoreCredentials:         true,
	}); err != nil {
		return nil, err
	}
	d := &device{
		client: client,
		events: map[id.EventID]json.RawMessage{},
		failed: map[id.EventID]string{},
		flows:  map[id.VerificationTransactionID]*flow{},
		seen:   map[id.RoomID]int64{},
	}
	syncer := client.Syncer.(*mautrix.DefaultSyncer)
	syncer.OnEvent(client.StateStoreSyncHandler)
	if d.helper, err = cryptohelper.NewCryptoHelper(client, []byte("in memory only"), crypto.NewMemoryStore(nil)); err != nil {
		return nil, err
	}
	d.helper.DecryptErrorCallback = func(evt *event.Event, err error) {
		d.lock.Lock()
		defer d.lock.Unlock()
		d.failed[evt.ID] = err.Error()
	}
	if err = d.helper.Init(ctx); err != nil {
		return nil, err
	}
	client.Crypto = d.helper
	d.verify = verificationhelper.NewVerificationHelper(client, d.helper.Machine(), nil, d, false, false, true)
	if err = d.verify.Init(ctx); err != nil {
		return nil, err
	}
	syncer.OnEvent(d.keep)
	go func() {
		for {
			if err := client.Sync(); err == nil {
				return
			}
			time.Sleep(time.Second)
		}
	}()
	return d, nil
}

// secret asks the account's other devices for the self-signing key, as a
// device verified by emoji has to, and derives the key for drafts from it.
func (d *device) secret(ctx context.Context) error {
	pub, err := d.helper.Machine().GetOwnCrossSigningPublicKeys(ctx)
	if err != nil {
		return err
	} else if pub == nil {
		return errors.New("the account has no cross-signing keys")
	}
	return d.helper.Machine().GetOrRequestSecret(ctx, id.SecretXSSelfSigning, func(seed string) (bool, error) {
		key, err := newDraftKey(seed, pub.SelfSigningKey.String())
		d.key = key
		return err == nil, err
	}, 30*time.Second)
}

func (d *device) draftURL(room string) string {
	return d.client.BuildClientURL("v3", "user", d.client.UserID, "rooms", room, "account_data", draftType)
}

// readDraft asks the server. A missing entry is no draft.
func (d *device) readDraft(ctx context.Context, room string) (*draft, error) {
	if d.key == nil {
		return nil, errors.New("this device has no self-signing key")
	}
	var content json.RawMessage
	_, err := d.client.MakeRequest(ctx, "GET", d.draftURL(room), nil, &content)
	if errors.Is(err, mautrix.MNotFound) {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	got, err := d.key.open(content, d.client.UserID.String(), room)
	if err == nil {
		d.lock.Lock()
		d.seen[id.RoomID(room)] = max(d.seen[id.RoomID(room)], *got.TS)
		d.lock.Unlock()
	}
	return got, err
}

func (d *device) writeDraft(ctx context.Context, room, body, reply string) (*draft, error) {
	was, err := d.readDraft(ctx, room)
	if err != nil {
		return nil, err
	}
	var replaces int64
	if was != nil {
		replaces = *was.TS
	}
	d.lock.Lock()
	ts := max(time.Now().UnixMilli(), d.seen[id.RoomID(room)]+1)
	d.seen[id.RoomID(room)] = ts
	d.lock.Unlock()
	next := draft{Body: &body, TS: &ts, Replaces: &replaces}
	if reply != "" && body != "" {
		next.RelatesTo = &draftRelatesTo{}
		next.RelatesTo.InReplyTo.EventID = reply
	}
	sealed, err := d.key.seal(next, d.client.UserID.String(), room)
	if err != nil {
		return nil, err
	}
	_, err = d.client.MakeRequest(ctx, "PUT", d.draftURL(room), sealed, nil)
	return &next, err
}

func (d *device) handle(ctx context.Context, r *request) (any, error) {
	mach := d.helper.Machine()
	txn := id.VerificationTransactionID(r.Flow)
	switch r.Do {
	case "bootstrap":
		// Cross-signing for an account that has none yet.
		_, _, err := mach.GenerateAndUploadCrossSigningKeysWithPassword(ctx, r.Password, "")
		if err != nil {
			return nil, err
		}
		if err = mach.SignOwnDevice(ctx, mach.OwnIdentity()); err != nil {
			return nil, err
		}
		return nil, mach.SignOwnMasterKey(ctx)
	case "send":
		resp, err := d.client.SendMessageEvent(ctx, id.RoomID(r.Room), event.NewEventType(r.Type), r.Content)
		if err != nil {
			return nil, err
		}
		return resp.EventID, nil
	case "events":
		d.lock.Lock()
		defer d.lock.Unlock()
		all := []json.RawMessage{}
		for _, one := range d.order {
			if raw := d.events[one]; r.Room == "" || inRoom(raw, r.Room) {
				all = append(all, raw)
			}
		}
		return map[string]any{"events": all, "failed": d.failed}, nil
	case "encrypted":
		return d.client.StateStore.IsEncrypted(ctx, id.RoomID(r.Room))
	case "join":
		_, err := d.client.JoinRoomByID(ctx, id.RoomID(r.Room))
		return nil, err
	case "flows":
		d.lock.Lock()
		defer d.lock.Unlock()
		all := map[string]flow{}
		for t, f := range d.flows {
			all[t.String()] = flow{f.State, f.From, f.Device, slices.Clone(f.Emoji), f.Why}
		}
		return all, nil
	case "verify":
		// The library asks only the devices it already knows of.
		if _, err := mach.FetchKeys(ctx, []id.UserID{id.UserID(r.User)}, true); err != nil {
			return nil, err
		}
		t, err := d.verify.StartVerification(ctx, id.UserID(r.User))
		return t, err
	case "accept":
		return nil, d.verify.AcceptVerification(ctx, txn)
	case "sas":
		return nil, d.verify.StartSAS(ctx, txn)
	case "confirm":
		return nil, d.verify.ConfirmSAS(ctx, txn)
	case "trusted":
		_, err := mach.FetchKeys(ctx, []id.UserID{d.client.UserID}, true)
		if err != nil {
			return nil, err
		}
		_, verified, err := mach.GetOwnVerificationStatus(ctx)
		return verified, err
	case "secret":
		return nil, d.secret(ctx)
	case "read-draft":
		return d.readDraft(ctx, r.Room)
	case "write-draft":
		return d.writeDraft(ctx, r.Room, r.Body, r.Reply)
	case "upload":
		// An encrypted file: its description without a caption or a type.
		plain, err := base64.StdEncoding.DecodeString(r.Data)
		if err != nil {
			return nil, err
		}
		file := attachment.NewEncryptedFile()
		file.EncryptInPlace(plain)
		up, err := d.client.UploadBytes(ctx, plain, "application/octet-stream")
		if err != nil {
			return nil, err
		}
		return event.EncryptedFileInfo{EncryptedFile: *file, URL: up.ContentURI.CUString()}, nil
	case "download":
		// "content" is the event's `file`, or "url" a plain one.
		var file event.EncryptedFileInfo
		if r.URL == "" {
			if err := json.Unmarshal(r.Content, &file); err != nil {
				return nil, err
			}
			r.URL = string(file.URL)
		}
		mxc, err := id.ParseContentURI(r.URL)
		if err != nil {
			return nil, err
		}
		bytes, err := d.client.DownloadBytes(ctx, mxc)
		if err == nil && file.URL != "" {
			bytes, err = file.Decrypt(bytes)
		}
		return base64.StdEncoding.EncodeToString(bytes), err
	case "logout":
		d.client.StopSync()
		_, err := d.client.Logout(ctx)
		return nil, err
	}
	return nil, fmt.Errorf("unknown request %q", r.Do)
}

func inRoom(raw json.RawMessage, room string) bool {
	var e struct {
		Room string `json:"room_id"`
	}
	return json.Unmarshal(raw, &e) == nil && e.Room == room
}

func main() {
	ctx := context.Background()
	var out, lock sync.Mutex
	devices := map[string]*device{}
	answer := func(r *request, ok any, err error) {
		reply := map[string]any{"id": r.ID, "ok": ok}
		if err != nil {
			reply = map[string]any{"id": r.ID, "error": err.Error()}
		}
		line, err := json.Marshal(reply)
		if err != nil {
			line, _ = json.Marshal(map[string]any{"id": r.ID, "error": err.Error()})
		}
		out.Lock()
		defer out.Unlock()
		_, _ = os.Stdout.Write(append(line, '\n'))
	}
	in := bufio.NewScanner(os.Stdin)
	in.Buffer(nil, 64<<20)
	for in.Scan() {
		r := &request{}
		if err := json.Unmarshal(in.Bytes(), r); err != nil {
			fmt.Fprintln(os.Stderr, "bad request:", err)
			continue
		}
		go func() {
			if r.Do == "register" {
				made, err := register(ctx, r)
				answer(r, made, err)
				return
			}
			if r.Do == "login" {
				d, err := login(ctx, r)
				if err != nil {
					answer(r, nil, err)
					return
				}
				lock.Lock()
				devices[r.Who] = d
				lock.Unlock()
				answer(r, map[string]any{
					"user_id": d.client.UserID, "device_id": d.client.DeviceID, "access_token": d.client.AccessToken,
				}, nil)
				return
			}
			lock.Lock()
			d := devices[r.Who]
			lock.Unlock()
			if d == nil {
				answer(r, nil, fmt.Errorf("nobody signed in as %q", r.Who))
				return
			}
			ok, err := d.handle(ctx, r)
			answer(r, ok, err)
		}()
	}
}
