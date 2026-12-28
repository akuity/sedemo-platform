# Commit signing key

Kargo commits as **Akuity Bot** and signs with one GPG key for all teams. Until
the key exists, commits still work but are unsigned.

The key must have **no passphrase**, and its name and email must match
`commitSigning` in [`kargo-chart/platform-controls.yaml`](kargo-chart/platform-controls.yaml).

## 1. Create it

Needs AWS access. The throwaway keyring keeps the key out of your own.

```bash
export GNUPGHOME=$(mktemp -d)
gpg --batch --passphrase '' --quick-gen-key \
  'Akuity Bot <akuitybot@akuity.io>' ed25519 sign 1y
gpg --armor --export akuitybot@akuity.io   # public key, for step 2

aws secretsmanager create-secret \
  --region us-west-2 \
  --name golden-path-kargo-signing-key \
  --secret-string "$(gpg --armor --export-secret-keys akuitybot@akuity.io \
    | jq -Rs '{"signing-key": .}')"

rm -rf "$GNUPGHOME"; unset GNUPGHOME
```

## 2. Add the public key to GitHub

Add it to the GitHub account that owns `akuitybot@akuity.io`, with that email
verified. Otherwise GitHub shows the commits as **Unverified**.

## 3. Sync it to Kargo

`secrets/` is synced by hand. Sync only this secret:

```bash
argocd app sync eso-secret-store-kargo \
  --resource external-secrets.io:ExternalSecret:akuity/golden-path-kargo-signing-key
```

## 4. Check it

Promote any team to dev, then:

```bash
gh api repos/akuity/sedemo-monorepo/commits/rendered/golden-path-payments/dev \
  --jq .commit.verification
```

**The key expires after a year.** After that every promotion fails at its commit
step. Repeat these steps before then, with `put-secret-value` instead of `create-secret`.
