package teleport

import "testing"

func TestHasNode(t *testing.T) {
	ls := []byte(`[{"kind":"node","spec":{"hostname":"teleport"}},{"kind":"node","spec":{"hostname":"devbox"}}]`)
	for host, want := range map[string]bool{"devbox": true, "other": false} {
		got, err := HasNode(ls, host)
		if err != nil || got != want {
			t.Errorf("HasNode(%s) = %v, %v; want %v", host, got, err, want)
		}
	}
	if _, err := HasNode([]byte("not json"), "devbox"); err == nil {
		t.Error("HasNode accepted bad JSON")
	}
}
