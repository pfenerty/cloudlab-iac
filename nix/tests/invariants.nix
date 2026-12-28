# The devbox's security invariants, as a NixOS VM test (lab-9v1.6): what
# devbox-check reports on a live box after the fact, proven on every pull
# request before an image is made.
#
# It boots nix/system.nix, the box's own configuration, with the sample
# devbox-config (internal/config/testdata/sample.json) and a blank data
# disk. What only the GCE image has (host.nix: GCE's disks, Flox, Rex, the
# image's extra paths) is left out: it is arm64-only, and none of it is a
# boundary. Teleport and tbot are stubs at the cluster's version: the real
# ones can't join a cluster from here, so the test checks the units and the
# configs they're given rather than the joins.
#
#   nix build .#checks.x86_64-linux.invariants        (CI: KVM)
#   nix build .#checks.aarch64-linux.invariants       (the Linux builder)
#
# Each block names the finding it guards (lab-xp8, lab-w1z).
{
  pkgs,
  self,
  nixpkgs,
  nixpkgs-unstable,
}:
let
  sample = builtins.fromJSON (builtins.readFile ../../internal/config/testdata/sample.json);
  inherit (sample.agents.main) user;

  # Teleport's binaries as do-nothing services, at the version the
  # deployment's assertion expects.
  teleportStub =
    pkgs.runCommand "teleport-stub" { inherit (pkgs.callPackage ../teleport.nix { }) version; }
      ''
        mkdir -p $out/bin
        for n in teleport tbot tsh tctl; do
          printf '#!%s\nexec %s infinity\n' ${pkgs.runtimeShell} ${pkgs.coreutils}/bin/sleep >$out/bin/$n
          chmod +x $out/bin/$n
        done
      '';

  # A fixed-output build (it has the network) that tries the metadata
  # server, started by an unprivileged user through the daemon. It always
  # fails; its log says whether it got through.
  probe = pkgs.writeText "metadata-probe.nix" ''
    let
      bash = builtins.storePath "${pkgs.bash}";
      curl = builtins.storePath "${pkgs.curl}";
    in
    derivation {
      name = "metadata-probe";
      system = builtins.currentSystem;
      builder = "''${bash}/bin/bash";
      args = [ "-c" "if ''${curl}/bin/curl -sS -m 5 -o /dev/null http://169.254.169.254/; then echo PROBE=reached; else echo PROBE=blocked-$?; fi; exit 1" ];
      outputHashMode = "flat";
      outputHashAlgo = "sha256";
      outputHash = "${pkgs.lib.fakeSha256}";
    }
  '';
in
pkgs.testers.runNixOSTest {
  name = "devbox-invariants";

  node.specialArgs = { inherit self nixpkgs nixpkgs-unstable; };

  nodes.machine =
    { lib, ... }:
    {
      imports = [ ../system.nix ];

      devbox.config = sample;
      devbox.teleportPackage = teleportStub;

      # devbox-setup reads the template's metadata, which this VM hasn't
      # got (the config is set above), and the idle timer would power it
      # off.
      systemd.services.devbox-setup.wantedBy = lib.mkForce [ ];
      systemd.timers.devbox-idle.wantedBy = lib.mkForce [ ];

      # The data disk: blank, as a new deployment's is (data.nix formats
      # it); here a second virtio disk, not GCE's by-id name.
      virtualisation.emptyDiskImages = [ 2048 ];
      virtualisation.fileSystems."/data" = {
        device = lib.mkForce "/dev/vdb";
        fsType = "ext4";
        autoFormat = true;
        options = [ "nofail" ];
      };
      virtualisation.fileSystems."/home" = {
        device = "/data/home";
        fsType = "none";
        options = [
          "bind"
          "nofail"
        ];
        depends = [ "/data" ];
      };

      virtualisation.memorySize = 3072;
      virtualisation.diskSize = 4096;
      virtualisation.additionalPaths = [
        pkgs.bash
        pkgs.curl
      ];
      environment.etc."devbox-test/metadata-probe.nix".source = probe;
    };

  testScript = ''
    import json, shlex

    agents = json.loads(${builtins.toJSON (builtins.toJSON sample.agents)})
    agent_users = sorted(a["user"] for a in agents.values())
    a_user, b_user = agent_users[0], agent_users[1]

    def as_user(u, cmd):
        return f"runuser -u {u} -- env HOME=$(getent passwd {u} | cut -d: -f6) sh -c {shlex.quote(cmd)}"

    machine.wait_for_unit("multi-user.target")
    machine.wait_until_succeeds("mountpoint -q /home")
    machine.wait_for_unit("devbox-homes.service")

    with subtest("homes are on the data disk and their owners' alone"):
        for u in ["dev"] + agent_users:
            machine.succeed(f"test -d /home/{u}")
            mode, owner = machine.succeed(f"stat -c '%a %U' /home/{u}").split()
            assert mode == "750" and owner == u, f"/home/{u}: {mode} {owner}"
        machine.succeed("findmnt -n -o SOURCE /data | grep -q vdb")

    # The metadata server, faked: 169.254.169.254 and fd20:ce::254 on
    # loopback, so packets to it pass the output hook as on GCE.
    machine.succeed(
        "ip addr add 169.254.169.254/32 dev lo",
        "ip -6 addr add fd20:ce::254/128 dev lo",
        "systemd-run --unit=fake-metadata python3 -m http.server --bind :: 80",
    )
    machine.wait_until_succeeds("curl -fsS -m 2 -o /dev/null http://169.254.169.254/")

    def metadata(u):
        out = machine.succeed(as_user(u,
            "for a in 169.254.169.254 '[fd20:ce::254]'; do "
            "curl -gsS -m 5 -o /dev/null http://$a/ 2>/dev/null; echo $?; done"))
        return out.split()

    with subtest("root reaches the metadata server (Teleport, the tbots, devbox-setup)"):
        assert metadata("root") == ["0", "0"], metadata("root")

    with subtest("dev and every agent are refused it, v4 and v6 (lab-w1z)"):
        for u in ["dev"] + agent_users:
            # 7: connection refused (the firewall's reject), not a timeout.
            got = metadata(u)
            assert got == ["7", "7"], f"{u}: {got}"

    with subtest("a fixed-output Nix build is refused it, whoever asks (lab-xp8)"):
        for u in ["dev", a_user]:
            build_log = machine.fail(as_user(u, "nix-build --no-out-link /etc/devbox-test/metadata-probe.nix 2>&1"))
            assert "PROBE=blocked-7" in build_log, f"{u}'s build: {build_log}"
            assert "PROBE=reached" not in build_log, f"{u}'s build reached it"

    with subtest("only root is a trusted Nix user (lab-xp8)"):
        out = machine.succeed("nix config show trusted-users").strip()
        assert out == "root", out

    with subtest("dev is not root (lab-w1z)"):
        machine.fail(as_user("dev", "sudo -n true"))
        machine.fail(as_user("dev", "sudo -n -u devbox-admin true"))
        machine.succeed(as_user("dev", f"sudo -n -u {a_user} true"))
        groups = machine.succeed("id -nG dev").split()
        for g in ["wheel", "sudo", "docker", "nixbld"]:
            assert g not in groups, f"dev is in {g}"
        members = machine.succeed("getent group docker | cut -d: -f4").strip()
        assert members == "", f"docker group: {members}"

    with subtest("agents have no sudo, and can't reach each other or dev"):
        for u in agent_users:
            machine.fail(as_user(u, "sudo -n true"))
        machine.fail(as_user(a_user, f"sudo -n -u {b_user} true"))
        machine.fail(as_user(a_user, f"ls /home/{b_user}"))
        machine.fail(as_user(b_user, f"ls /home/{a_user}"))
        machine.fail(as_user(a_user, "ls /home/dev"))
        machine.fail(as_user(a_user, f"sudo -n -u {b_user} cat /home/{b_user}/.claude/settings.json"))

    with subtest("the units that write into homes run as their owners (lab-w1z)"):
        units = ["devbox-dev-session"] + [
            f"devbox-agent-{n}-{k}" for n in agents for k in ["session", "config"]
        ]
        owner = {"devbox-dev-session": "dev"}
        owner.update({f"devbox-agent-{n}-{k}": a["user"] for n, a in agents.items() for k in ["session", "config"]})
        for unit in units:
            got = machine.succeed(f"systemctl show -P User {unit}").strip()
            assert got == owner[unit], f"{unit} runs as {got or 'root'}"

    with subtest("a home's symlinks don't lead those units into root's files (lab-w1z)"):
        # Root-owned targets, and each user's home paths pointed at them.
        machine.succeed(
            "mkdir -p /etc/canary && echo canary >/etc/canary/file && chmod 0644 /etc/canary/file",
            "mkdir -p /etc/canary/dir && chmod 0755 /etc/canary/dir",
        )
        machine.succeed(as_user("dev",
            "cd ~ && rm -rf .gitconfig.local .config/git && mkdir -p .config && "
            "ln -s /etc/canary/file .gitconfig.local && ln -s /etc/canary/dir .config/git"))
        for u in agent_users:
            machine.succeed(as_user(u,
                "cd ~ && rm -rf .claude .kube .config/gcloud && mkdir -p .config && "
                "ln -s /etc/canary/dir .claude && ln -s /etc/canary/dir .kube && "
                "ln -s /etc/canary/dir .config/gcloud"))
        for unit in units:
            machine.execute(f"systemctl restart {unit}")
        assert machine.succeed("cat /etc/canary/file").strip() == "canary"
        left = machine.succeed("find /etc/canary/dir -mindepth 1").strip()
        assert left == "", f"written through a symlink: {left}"

    with subtest("Claude Code's sandbox is required for everyone"):
        s = json.loads(machine.succeed("cat /etc/claude-code/managed-settings.json"))["sandbox"]
        assert s["enabled"] and s["failIfUnavailable"] and not s["allowUnsandboxedCommands"], s

    def exec_config(unit, flag):
        argv = machine.succeed(f"systemctl show -P ExecStart {unit}")
        args = argv.split("argv[]=")[1].split(";")[0].split()
        return json.loads(machine.succeed(f"cat {args[args.index(flag) + 1]}"))

    with subtest("the Teleport node starts, joined by the VM's identity, its state on the data disk"):
        machine.wait_for_unit("teleport.service")
        t = exec_config("teleport", "--config")
        assert t["teleport"]["nodename"] == ${builtins.toJSON sample.name}, t
        assert t["teleport"]["proxy_server"] == ${builtins.toJSON sample.teleport.proxy_addr}, t
        assert t["teleport"]["join_params"] == {"method": "gcp", "token_name": ${builtins.toJSON sample.teleport.node_token_name}}, t
        assert t["teleport"]["data_dir"] == "/data/teleport", t
        assert not t["auth_service"]["enabled"] and not t["proxy_service"]["enabled"], t
        assert t["ssh_service"]["labels"] == {"env": "dev", "kind": "persistent"}, t
        assert machine.succeed("stat -c %a /data/teleport").strip() == "700"

    with subtest("each identity's tbot starts as its own bot, its outputs readable by that user alone"):
        bots = {f"devbox-agent-{n}-tbot": a for n, a in agents.items()}
        bots["devbox-dev-tbot"] = dict(user="dev", **${builtins.toJSON sample.dev.identity})
        for unit, a in bots.items():
            machine.wait_for_unit(f"{unit}.service")
            c = exec_config(unit, "-c")
            assert c["onboarding"] == {"join_method": "gcp", "token": a["token_name"]}, (unit, c)
            for s in c["services"]:
                if "selector" in s and "name" in s["selector"]:
                    assert s["selector"]["name"] == a["bot_name"], (unit, s)
                assert s["destination"]["readers"] == [{"user": a["user"]}], (unit, s)
            assert any(${builtins.toJSON sample.jwt_audience} in s.get("audiences", []) for s in c["services"]), (unit, c)
  '';
}
