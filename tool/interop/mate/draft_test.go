package main

import (
	"os"
	"regexp"
	"testing"

	"encoding/json"
)

// The document's own test vector, read out of the document.
func TestVector(t *testing.T) {
	doc, err := os.ReadFile("../../../docs/draft-sync-msc.md")
	if err != nil {
		t.Fatal(err)
	}
	block := func(name string) []byte {
		m := regexp.MustCompile("(?s)<!-- vector " + name + " -->\n```json\n(.*?)\n```").FindSubmatch(doc)
		if m == nil {
			t.Fatalf("no vector %s", name)
		}
		return m[1]
	}
	var in struct {
		Seed   string `json:"self_signing_private_key"`
		Public string `json:"self_signing_public_key"`
		User   string `json:"user_id"`
		Room   string `json:"room_id"`
	}
	if err = json.Unmarshal(block("input"), &in); err != nil {
		t.Fatal(err)
	}
	key, err := newDraftKey(in.Seed, in.Public)
	if err != nil {
		t.Fatal(err)
	}
	d, err := key.open(block("event"), in.User, in.Room)
	if err != nil {
		t.Fatal(err)
	}
	if *d.Body != "Running ten minutes late" || d.RelatesTo.InReplyTo.EventID != "$original:example.org" ||
		*d.Replaces != 0 || *d.TS != 1766707200000 {
		t.Fatalf("read %+v", d)
	}
	sealed, err := key.seal(*d, in.User, in.Room)
	if err != nil {
		t.Fatal(err)
	}
	content, _ := json.Marshal(sealed)
	if _, err = key.open(content, in.User, in.Room); err != nil {
		t.Fatal(err)
	}
	if _, err = key.open(content, in.User, "!other:example.org"); err == nil {
		t.Fatal("a draft opened in another room")
	}
}
