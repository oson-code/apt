# OSONCODE APT repository

One signed APT repository for every OSONCODE app that ships a `.deb`, served from GitHub Pages at
<https://oson-code.github.io/apt>. It holds no packages of its own: a workflow collects the
`.deb` files attached to each product's GitHub releases, signs an index for them, and publishes
the result.

## For users

```bash
sudo wget -qO /etc/apt/sources.list.d/osoncode.sources https://oson-code.github.io/apt/osoncode.sources
sudo apt update
sudo apt install clipy
```

`osoncode.sources` holds the repository's address and its signing key, so this is the only file
to download. It needs apt 2.4 or newer: Ubuntu 22.04, Linux Mint 21, Debian 12 and later.
`sudo apt upgrade` then updates the apps with the rest of the system.

## How it works

| File | Role |
|---|---|
| `products.txt` | the GitHub repositories whose releases go in |
| `scripts/build-repo.sh` | downloads the `.deb` files of each product's last 3 releases, checks them against the release's `SHA256SUMS`, and writes the signed repository and its web page |
| `web/index.html` | the web page, which the build fills in with the address, the key fingerprint and the packages |
| `.github/workflows/publish.yml` | builds and deploys the repository: hourly, on each push to `main`, by hand, and when a product asks |
| `scripts/test-repo.sh` | the end-to-end test, see below |

The repository has one suite, `stable`, and one component, `main`, for `amd64` and `arm64`.
Drafts and pre-releases are left out. A release without a `SHA256SUMS`, or whose checksums do not
match, is left out with a warning on the run, so it never holds back the other products.

The packages decide where they install: apt only installs a package whose dependencies the
system has. Purge 0.1.0, for example, needs GTK 4.18 and libadwaita 1.8, so it installs on
Ubuntu 26.04 but not on 24.04.

## Add a product

1. Attach the `.deb` files and a `SHA256SUMS` that lists them to the product's GitHub releases.
2. Add its `owner/name` to `products.txt` and push. The push publishes the repository.

New releases of the products already listed appear within the hour. To publish one at once, add
this step to the end of the product's release workflow:

```yaml
      - name: Update the OSONCODE APT repository
        env:
          GH_TOKEN: ${{ secrets.APT_REPO_TOKEN }}
        run: |
          if [ -z "$GH_TOKEN" ]; then
            echo "No APT_REPO_TOKEN secret: the APT repository picks this release up within the hour."
            exit 0
          fi
          gh api repos/oson-code/apt/dispatches -f event_type=release
```

`APT_REPO_TOKEN` is a fine-grained personal access token of the `oson-code` account with access to
this repository only and the "Contents: Read and write" permission, saved as a secret in the
product's repository.

## Set up

Once, by the owner of the `oson-code` account:

1. Create the public repository `oson-code/apt` and push this one to it, on the `main` branch.
2. Settings → Pages → Source: **GitHub Actions**.
3. Settings → Secrets and variables → Actions → New repository secret: `APT_SIGNING_KEY`, with the
   output of `gpg --armor --export-secret-keys 22FB806563F7805D10B965259CE3A35355702DA9`.
4. Actions → Publish → Run workflow.

The signing key is "OSONCODE APT Repository", ed25519, fingerprint
`22FB 8065 63F7 805D 10B9 6525 9CE3 A353 5570 2DA9`. Every user's `osoncode.sources` holds it, so
keep a backup of the private key somewhere safe: a new key means every user has to download
`osoncode.sources` again.

GitHub turns off the hourly schedule in a public repository after 60 days without a commit. The
dispatch from the products, a push or a run by hand still publishes, and re-enabling the workflow
under Actions restores the schedule.

## Test

```bash
scripts/test-repo.sh
```

builds the repository from the current releases with a throwaway key, serves it from a container,
and on clean Ubuntu 22.04, 24.04 and 26.04 and Debian 12 and 13 containers adds it with
`osoncode.sources`, runs `apt update`, and installs every package whose dependencies that release
has. It needs Docker and a logged-in `gh`.
