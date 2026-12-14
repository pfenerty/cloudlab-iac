# modules/gcp/octo-sts

[Octo STS](https://github.com/octo-sts/app), self-hosted on Cloud Run: GitHub
tokens for anything that can show an OIDC token, here the coding agents'
Teleport-issued JWT-SVIDs. It replaces a GitHub App key on the dev workspace.

```
agent --JWT-SVID (aud = this service's domain)--> Octo STS
Octo STS: issuer allowed? policy <owner>/.github/.github/chainguard/<identity>.sts.yaml matches sub?
         --App JWT signed in KMS--> GitHub: installation token, limited to the policy's repos and permissions
agent <--token (1 hour)--
```

A request names an owner and an identity:

```sh
curl -H "Authorization: Bearer $JWT" "https://<domain>/sts/exchange?scope=pfenerty&identity=homelab"
```

## What it builds

- A Cloud Run service running the upstream image, pinned by digest and pulled
  through an Artifact Registry mirror of ghcr.io (Cloud Run can't pull from
  ghcr.io itself). It scales to zero.
- Its service account, `octo-sts@`, whose only grant is signing with the
  App's key.
- A KMS key (`octo-sts/github-app`, import-only, sign-only) for the GitHub
  App's private key. The key is imported once and never leaves KMS.

The service answers on Cloud Run's deterministic URL,
`octo-sts-<project number>.<region>.run.app`. That's also the audience a
caller's token must carry, since the policies name no other.

## Trust

- `allowed_issuers` (`OCTOSTS_ALLOWED_ISSUERS`): Octo STS refuses tokens from
  any other issuer, before reading a policy. The lab passes only Teleport's
  workload identity issuer, `https://teleport.pfenerty.dev/workload-identity`,
  whose discovery document and keys the proxy serves publicly.
- Policies are owner-level files in the owner's `.github` repository
  (`ORG_POLICY_REPO`). Each names the SPIFFE ID it admits, the repositories
  the token covers, and its permissions. The token gets only those, whatever
  the App itself may do. The root's `github.tf` creates `pfenerty/.github`,
  protects it with the `humans-merge` ruleset and writes the policies, so a
  change to who gets what is a reviewed change to this repository.
- A repository can also carry its own policy (`.github/chainguard/` in that
  repo), good only for tokens on that repo. Upstream's
  `OCTOSTS_ORG_POLICY_ONLY`, which turns those off, isn't in a release yet
  (v0.14.4); set it once it is.

## Setting it up

1. Apply with `github_app = null`: this creates the key, the service account
   and the mirror, but not the service.
2. In the GitHub App's settings (`cloudlab-agents`), note the App ID (a
   number, not the client ID). Check its repository permissions cover every
   policy: Contents, Pull requests, Issues read and write; Actions, Checks,
   Commit statuses read; Metadata read. Generate a new private key.
3. Import it into KMS. The import job takes a minute to become active, and
   expires after three days:

   ```sh
   P=pfenerty-cloudlab; L=us-central1
   openssl pkcs8 -topk8 -nocrypt -inform PEM -outform DER -in app.pem -out app.der
   gcloud kms import-jobs create github-app-1 --project $P --location $L --keyring octo-sts \
     --import-method rsa-oaep-3072-sha256-aes-256 --protection-level software
   gcloud kms import-jobs describe github-app-1 --project $P --location $L --keyring octo-sts --format 'value(state)'  # ACTIVE
   gcloud kms keys versions import --project $P --location $L --keyring octo-sts --key github-app \
     --import-job github-app-1 --algorithm rsa-sign-pkcs1-2048-sha256 --target-key-file app.der
   rm app.pem app.der
   ```

4. Set `github_app = { id = <App ID> }` and apply again. `curl https://<domain>/`
   answers with a pointer to the docs.

To rotate the key, import a new version, set `key_version`, apply, then delete
the old key in the App's settings.
