# ShipHook website

The landing page, product screenshots, captioned product film and searchable wiki for [shiphook.maxhewett.com](https://shiphook.maxhewett.com/). The site is static. It can be built on any machine with Python 3 using the committed captures.

## Build and preview

From the ShipHook repository:

```sh
python3 website/scripts/build.py
python3 -m http.server 8291 --bind 127.0.0.1 --directory website/dist
```

Open [the local preview](http://127.0.0.1:8291/). Edit the landing page in `public/index.html`, the guides in `guide/`, and guide titles or order in `scripts/build.py`. Rebuild after editing. The build generates navigation, section anchors for search, and a sitemap. It also versions stylesheet and media URLs so updated assets load when the site is redeployed.

## Refresh product media

Run this from the repository on macOS 26 or later with full Xcode 26 or later and a signed-in graphical desktop session:

```sh
python3 website/scripts/regenerate-media.py
python3 website/scripts/build.py
```

The script builds both current Xcode schemes in Debug with `SHIPHOOK_MEDIA` and separate bundle identifiers. It creates a disposable Tidal Notes Git checkout so the Developer app renders real Git diffs and history. The app captures guided setup, Working Copy, History, Xcode Archives and Build Activity with fictional server jobs. A local WebKit window renders the current dashboard template with fixture data for Status and Builds & Releases. AVFoundation renders the captioned product film and poster. The build also exports both app icons from their Icon Composer sources.

The generated files in `public/assets/media/` travel with the website source. The native captures use PNG so their rounded window corners stay transparent. Review the new screenshots and film before committing them. The timeline in `scripts/encode-overview.swift` controls titles, shot lengths, captions, camera framing and cursor paths. Camera centres and cursor positions use fractions of the capture measured from the top left. The homepage transcript is generated from the captions when the site builds. If a dashboard selector changes, update `scripts/dashboard-capture.swift`. The fixture build Mac state is in `AppState.loadMediaFixture()` and the Developer workspace is in `DeveloperView.captureWebsiteMedia()`.

Use `--keep-captures` to save the raw screenshots and icons in the printed scratch directory. After editing the film timeline, pass that directory to `--from-captures` to render again without rebuilding the demo apps.

Use `--developer-only` when the change is in the Developer app. This refreshes its screenshots and the film using the existing dashboard screenshots and ShipHook icon.

Use `--dashboard-only` to render light and dark dashboard screenshots from the current template and fixture data. This exports the web fixture without opening the native server window. To refresh the film from retained Developer captures, replace their `dashboard-builds.png` with the new capture and run with `--developer-only --from-captures`. The encoder emits the chapter names and timings alongside the captions so the homepage navigation follows the edited film.

Set `DEVELOPER_DIR` to use a non-default Xcode installation. Set `SHIPHOOK_MEDIA_PACKAGES` to reuse an existing compatible Swift package directory, or allow the first build to fetch its dependencies. Build and capture logs are under `.work/`. Keep the desktop session unlocked during capture. Bring the demo window to the foreground if the capture pauses after the app opens.

## Render the release feature grid

Edit `artwork/shiphook-release-grid.html` for the labels and layout. The grid references the website’s captures and app icons. From the repository root on macOS:

```sh
xcrun swiftc -parse-as-library website/scripts/render-release-grid.swift -o website/.work/render-release-grid
website/.work/render-release-grid website/artwork/shiphook-release-grid.html website/artwork/shiphook-2.0-developer-1.0.png
```

## Deploy to the Mac server

Build the site locally and package the deployment files from the repository. The server only needs OrbStack and Docker Compose.

```sh
python3 website/scripts/build.py
COPYFILE_DISABLE=1 tar -C website -czf /tmp/shiphook-website.tar.gz Dockerfile .dockerignore compose.yaml nginx.conf dist
```

Upload the archive to the deployment account. Extract it in a dedicated directory owned by that account. From that directory:

```sh
docker context show
docker compose config --quiet
docker compose up --build -d --wait
curl --fail http://127.0.0.1:8291/healthz
curl --fail --silent http://127.0.0.1:8291/wiki/ >/dev/null
```

The site publishes on the Mac’s IPv4 loopback only. With `cloudflared` running on the Mac, use `http://127.0.0.1:8291` as the HTTP origin for the public hostname `shiphook.maxhewett.com`. If the connector runs in Docker, attach it to the website service’s Docker network and route to `http://site:8080` from inside that network. Then check the public homepage, wiki and video playback.

For updates, keep the previous deployment archive or tag each build via `SHIPHOOK_SITE_TAG`. Run the same deployment and health checks. Redeploy the previous archive to roll back.

## SSH handoff

For a remote deployment, provide the SSH hostname or VPN address, port, and a dedicated macOS username with access to the OrbStack Docker context. Confirm the account can write to the deployment directory and share the server’s SSH host-key fingerprint through a trusted channel. Once those details are available, generate a dedicated deployment key on the deploying Mac and install its **public** half in that account’s `~/.ssh/authorized_keys`. Keep the private key on the deploying Mac. Cloudflare Tunnel setup can stay with the server owner.
