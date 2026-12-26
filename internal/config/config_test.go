package config

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// sample is Terraform's render with modules/gcp/workspace/tests/
// boot-script.tfvars. CI also validates a fresh render
// (scripts/check-devbox-config), so this can't drift far.
func sample(t *testing.T) []byte {
	t.Helper()
	b, err := os.ReadFile("testdata/sample.json")
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// mutate decodes the sample into a generic map, applies f, and re-encodes.
func mutate(t *testing.T, f func(m map[string]any)) []byte {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal(sample(t), &m); err != nil {
		t.Fatal(err)
	}
	f(m)
	b, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func agent(m map[string]any, name string) map[string]any {
	return m["agents"].(map[string]any)[name].(map[string]any)
}

func TestSampleParsesStrictly(t *testing.T) {
	c, err := Parse(sample(t), Options{Strict: true})
	if err != nil {
		t.Fatal(err)
	}
	if c.Name != "devbox" || c.Project != "example-project" || c.DataDisk != "devbox-data" {
		t.Errorf("got name %q project %q data disk %q", c.Name, c.Project, c.DataDisk)
	}
	if got := c.AgentNames(); strings.Join(got, ",") != "docs,main" {
		t.Errorf("AgentNames() = %v", got)
	}
	main := c.Agents["main"]
	if main.UID != 2001 || main.GitHubPolicies["example/planning"] != "main-read" {
		t.Errorf("main: uid %d, policies %v", main.UID, main.GitHubPolicies)
	}
	if c.GitHub == nil || c.GitHub.Reviewer == nil || *c.GitHub.Reviewer != "example-reviewer" {
		t.Errorf("github: %+v", c.GitHub)
	}
	if c.Dev.Identity == nil || c.Dev.Identity.BotName != "devbox-dev" {
		t.Errorf("dev identity: %+v", c.Dev.Identity)
	}
	if c.Checkouts["example/planning"] != "code/common" {
		t.Errorf("checkouts: %v", c.Checkouts)
	}
}

func TestVersion(t *testing.T) {
	for _, tc := range []struct {
		name string
		f    func(m map[string]any)
		want string
	}{
		{"newer", func(m map[string]any) { m["version"] = 2 }, "version 2, this tool understands 1"},
		{"missing", func(m map[string]any) { delete(m, "version") }, "no version"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Parse(mutate(t, tc.f), Options{})
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("err = %v, want %q", err, tc.want)
			}
		})
	}
}

func TestUnknownFields(t *testing.T) {
	b := mutate(t, func(m map[string]any) { m["added_later"] = true })
	if _, err := Parse(b, Options{}); err != nil {
		t.Errorf("lenient: %v", err)
	}
	if _, err := Parse(b, Options{Strict: true}); err == nil || !strings.Contains(err.Error(), "added_later") {
		t.Errorf("strict: err = %v, want unknown field", err)
	}
}

func TestTrailingData(t *testing.T) {
	b := append(sample(t), []byte(`{}`)...)
	if _, err := Parse(b, Options{}); err == nil {
		t.Error("parsed a document with trailing data")
	}
}

func TestNotJSON(t *testing.T) {
	if _, err := Parse([]byte("#!/bin/bash"), Options{}); err == nil {
		t.Error("parsed a shell script")
	}
}

func TestValidate(t *testing.T) {
	for _, tc := range []struct {
		name string
		f    func(m map[string]any)
		want string
	}{
		{"bad name", func(m map[string]any) { m["name"] = "Devbox" }, "name"},
		{"no project", func(m map[string]any) { m["project"] = "" }, "project is empty"},
		{"bad shell", func(m map[string]any) { m["dev"].(map[string]any)["shell"] = "/bin/sh" }, "dev.shell"},
		{"no agents", func(m map[string]any) { m["agents"] = map[string]any{} }, "at least one identity"},
		{"default missing", func(m map[string]any) { m["agent_default"] = "nobody" }, "agent_default"},
		{"uid range", func(m map[string]any) { agent(m, "main")["uid"] = 2000 }, "outside 2001-2099"},
		{"duplicate uid", func(m map[string]any) { agent(m, "docs")["uid"] = 2001 }, "is also"},
		{"wrong user", func(m map[string]any) { agent(m, "main")["user"] = "root" }, "want agent-main"},
		{"relative home", func(m map[string]any) { agent(m, "main")["home"] = "home/agent-main" }, "absolute"},
		{"repo twice", func(m map[string]any) { agent(m, "docs")["repos"] = []any{"Example/App"} }, "default"},
		{"policy for another", func(m map[string]any) {
			agent(m, "main")["github_policies"] = map[string]any{"example/app": "docs"}
		}, "want main or main-read"},
		{"kube without kubeconfig", func(m map[string]any) { agent(m, "main")["kubeconfig"] = "" }, "no kubeconfig"},
		{"null credential config", func(m map[string]any) { agent(m, "main")["credential_config"] = nil }, "credential_config"},
		{"checkout escapes", func(m map[string]any) {
			m["checkouts"] = map[string]any{"example/app": "code/../../etc"}
		}, "no . or .. parts"},
		{"checkout absolute", func(m map[string]any) {
			m["checkouts"] = map[string]any{"example/app": "/etc"}
		}, "relative path"},
		{"shell file escapes", func(m map[string]any) { m["agent_shell_files"] = []any{"../x"} }, "agent_shell_files"},
		{"sts over http", func(m map[string]any) {
			m["github"].(map[string]any)["sts_url"] = "http://sts.example.com"
		}, "https:// only"},
		{"claude auth", func(m map[string]any) { m["claude"].(map[string]any)["auth"] = "password" }, "claude.auth"},
		{"subscription without token", func(m map[string]any) {
			m["claude"].(map[string]any)["claude_oauth_token_secret"] = nil
		}, "needs claude_oauth_token_secret"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Parse(mutate(t, tc.f), Options{Strict: true})
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("err = %v, want it to mention %q", err, tc.want)
			}
		})
	}
}

func TestNoGitHub(t *testing.T) {
	b := mutate(t, func(m map[string]any) { m["github"] = nil })
	c, err := Parse(b, Options{Strict: true})
	if err != nil {
		t.Fatal(err)
	}
	if c.GitHub != nil {
		t.Errorf("GitHub = %+v, want nil", c.GitHub)
	}
}
