# Verified commits

Kargo pushes with `github-push` as the **Akuity Demobot** GitHub App, and GitHub
signs each commit. Kargo needs two shared secrets. **Both were added on 2026-12-29**,
by hand, and nothing is in AWS. Repeat these steps only to replace one. Without
them, promotions still work but commits aren't Verified.

You need `op`, `kubectl`, `gpg` and `kargo`, signed in to Kargo as an admin.

## 1. The GitHub App

The app is in the **Shared** 1Password vault as "Akuity Demobot GitHub App".

There is one secret per repo: `akuity-demobot-monorepo` and `akuity-demobot-platform`.
**They affect every Kargo project that uses those repos**, unless the project has
its own credentials for them. Kargo picks an exact repo match
over the `github.com/akuity` pattern used by the other shared credentials.

For `sedemo-platform`, change the name and the `repoURL`.

```bash
kubectl create secret generic akuity-demobot-monorepo \
  -n kargo-shared-resources --dry-run=client -o yaml \
  --from-literal=repoURL=https://github.com/akuity/sedemo-monorepo \
  --from-literal=githubAppClientID=Iv23liQwmt1JlfhfgBXQ \
  --from-literal=githubAppInstallationID=198745336 \
  --from-file=githubAppPrivateKey=<(op read "op://Shared/Akuity Demobot GitHub App/akuity-demobot.2026-12-28.private-key.pem") \
| kubectl label --local -f - kargo.akuity.io/cred-type=git -o yaml \
| kargo apply -f /dev/stdin
```

To undo it, delete the secret. Kargo goes back to the old credentials.

## 2. The throwaway key

`github-push` only lets GitHub sign commits that Kargo signed first. This key does
that. It never goes on GitHub. It has no passphrase, and its name and email must
match `commitSigning` in
[`kargo-chart/platform-controls.yaml`](kargo-chart/platform-controls.yaml).

A copy is in the **Shared** 1Password vault as "Kargo golden path signing key (GPG)".
If you make a new key, update that item too.

```bash
export GNUPGHOME=$(mktemp -d /tmp/gk.XXXX)
gpg --batch --passphrase '' --quick-gen-key 'Kargo <no-reply@kargo.io>' ed25519 sign never
kargo update generic-credentials --shared golden-path-kargo-signing-key \
  --set signingKey="$(gpg --armor --export-secret-keys no-reply@kargo.io)"
rm -rf "$GNUPGHOME"; unset GNUPGHOME
```

## 3. Check it

Promote any team to dev, then:

```bash
gh api repos/akuity/sedemo-monorepo/commits/rendered/golden-path-payments/dev \
  --jq '.author.login, .commit.verification.verified'
```

Expect `akuity-demobot[bot]` and `true`.
