# Releasing LinkBar

Release builds update themselves with Sparkle from a private Cloudflare service. Only people holding an access key can fetch the feed or a build.

- **Access**: the Worker in `updates-worker/` serves `appcast.xml` and `download/*` from the R2 bucket `linkbar-updates` to requests carrying `Authorization: Bearer <key>`. KV (`LINKBAR_BETA_TOKENS`) holds only SHA-256 hashes of keys.
- **Integrity**: the app accepts only a feed and DMG signed by the Sparkle key whose public half it shipped with (`SPARKLE_PUBLIC_ED_KEY` in the Makefile). A compromised bucket or Worker cannot push code.
- **Feed**: `https://linkbar.updates.smcleod.net/appcast.xml`, stamped into the bundle by `make release` only. Local builds (`make app`, `make install`) have no feed, so they never check and show no update controls.

## One-off setup

Needs `node`, `npm` and `jq` (for `beta-token.sh revoke`).

1. `make setup-release-keychain` stores the Apple signing identities and the notarisation key. `COPY_FROM=<service>` offers the values another app already stored under that Keychain service.
2. `make cli` once, which fetches Sparkle's tools.
3. `make setup-update-key`, then paste the printed public key into `SPARKLE_PUBLIC_ED_KEY` in the Makefile and commit. Back up the private key (`.build/artifacts/sparkle/Sparkle/bin/generate_keys --account linkbar -x <file>`) somewhere safe straight away.
4. `cd updates-worker && npm ci --ignore-scripts && node_modules/.bin/wrangler login`.
5. Create the storage, from `updates-worker/`:

    ```bash
    node_modules/.bin/wrangler r2 bucket create linkbar-updates
    node_modules/.bin/wrangler kv namespace create LINKBAR_BETA_TOKENS
    ```

    Decline the offer to add the binding, put the printed id in `updates-worker/wrangler.jsonc` and commit.
6. `make deploy-worker`. TLS on the hostname can fail for a few minutes after the first deploy. The hostname must have no DNS record of its own beforehand.

After the deploy, the service answers 401 without a key, 404 on an unknown path and 405 on POST:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://linkbar.updates.smcleod.net/appcast.xml
```

## Release

Run `make stamp-version` to set the CalVer (`YYYY.M.COMMITS`) in `Sources/CameraKit/Version.swift` and stamp CHANGELOG.md, commit, then:

```bash
make release
```

On a clean tree this runs, in order:

1. Preflight: the tag `v<version>` is free, HEAD follows the last release tag, the Apple credentials are present, the Keychain's Sparkle key matches `SPARKLE_PUBLIC_ED_KEY`, wrangler is logged in and the deployed service answers 401. A failure here changes nothing.
2. Lint and the unit tests.
3. Builds the app with the feed, signs it inside-out, then notarises and staples it.
4. Builds, signs, notarises and staples the DMG in `build/release/`.
5. Writes the appcast beside it, signed with the Sparkle key.
6. Verifies the DMG and feed against the public key in the built app, checks a one-byte change is rejected, and checks every URL is https on the feed's host. Sparkle sends the access key to every URL in the feed.
7. Moves the DMG and appcast to `dist/` and tags `v<version>`.
8. Uploads the DMG, then the appcast, then deletes the DMGs of the three tags just past the newest 5. The feed names only the newest release.

- `NO_PUBLISH=1` stops after the tag and skips the wrangler checks. `make publish` uploads the tagged build in `dist/`, and retries a failed upload.
- `NO_TAG=1` is a trial run: it skips the clean tree check, the tag and the upload. `make publish` refuses a version with no tag.
- The tag is local until pushed. Pruning reads local tags, so release from one clone.
- Sparkle compares the build number, which is the commit count. An install is offered nothing unless the feed's build number is higher than its own, so the preflight refuses a commit that does not follow the last release tag. Do not squash or rebase released history.

## Testers

```bash
scripts/beta-token.sh add <label>      # prints the key once
scripts/beta-token.sh revoke <label>
```

Send the tester the key and the DMG from `dist/`. They paste the key into Settings > General > Updates, and it lives in their login Keychain.

The app checks once a day and straight after a key is saved. A scheduled check never opens a window: the menu button in LinkBar's window gets a dot and an "Install LinkBar <version>…" item, and Settings shows the same. A manual check has a 60 second cooldown because the Worker allows 2 feed requests per key per minute.

## Rules that strand installs

Breaking any of these leaves existing installs unable to update, and each tester then needs a new DMG by hand.

- The feed URL (`UPDATES_ORIGIN`) is baked into shipped builds, so keep the hostname.
- A shipped build trusts one Sparkle key. To replace it, first ship a release signed by the old key that embeds the new public key, and wait for testers to take it. A lost key cannot be rotated this way.
- Sparkle's default Keychain account is shared with other projects, so every Sparkle tool call passes `--account linkbar`.
- Keep the bundle id (`net.smcleod.linkbar`) and signing team stable, so macOS keeps the camera permission across updates.

## Recovery

- **Upload failed**: `make publish`.
- **Failed before the tag** (build, notarisation or verify): fix the cause and run `make release` again.
- **Failed after the tag**: the build in `dist/` is good. `make publish` finishes it.
- **Bad release shipped**: fix, raise the version and `make release` again. Build numbers cannot go down, so there is no rollback.
- **Tester gets 401**: their key was revoked or mistyped. Issue a new one.
- **Worker change**: edit `updates-worker/src/index.js`, then `make deploy-worker` (runs its tests first).
