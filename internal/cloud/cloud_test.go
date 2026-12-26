package cloud

import "testing"

func TestTemplateNameRe(t *testing.T) {
	re := TemplateNameRe("devbox")
	for name, want := range map[string]bool{
		"devbox-20261226093000123400000001": true,
		"devbox-image-20261226":             false,
		"devbox-":                           false,
		"other-devbox-1":                    false,
	} {
		if got := re.MatchString(name); got != want {
			t.Errorf("%s: %v, want %v", name, got, want)
		}
	}
}
