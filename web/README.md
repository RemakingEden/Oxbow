# Public spot viewer

This read-only static site shows a project's map and, when a spot ID is supplied, its photographs on a slider. It has no database or administrator sign-in and can be hosted on any domain. Project addresses and spot IDs appear in links, so browsers and web servers may retain them in history or access logs.

## Run it locally

Install Docker with Compose, then run this from `web/`:

```sh
docker compose up --build -d
```

Open `http://localhost:8080`. Enter a public HTTPS project URL or open a link such as:

```text
http://localhost:8080/?projectUrl=https%3A%2F%2Fphotos.example.org&spotId=11111111-1111-4111-8111-111111111111
```

Replace the example spot ID with a published spot's UUID. Omit `spotId` to show its map. The site's address can be any HTTPS domain; the files use relative paths. Stop the local container with `docker compose down`.

The project backend must include the public browser-read CORS support in this repository. Older backends will show a connection error in the browser. No administrator credential is sent. A deleted spot is unavailable to public visitors. If port 8080 is occupied, set `WEB_BIND=127.0.0.1:18080` before `docker compose up` and use that port in the browser.

## Host it on your own domain

The repository's GitHub Pages workflow publishes these static viewer files
when web code reaches `main`. A maintainer can also rerun it manually from
**Actions → Publish website → Run workflow** on `main`. The site's custom
domain can be `oxbowapp.io`; the viewer's
no-query URL shows its project URL welcome screen. Configure the custom
domain in the repository's **Settings → Pages** before changing DNS. For an
apex domain, GitHub Pages requires A records pointing to
`185.199.108.153`, `185.199.109.153`, `185.199.110.153`, and
`185.199.111.153`. Point `www` directly to `RemakingEden.github.io` with a
CNAME record if both addresses should work. Leave MX and TXT records for
email unchanged. Once DNS resolves, enable **Enforce HTTPS** in Pages settings.
The [GitHub Pages domain guide](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/managing-a-custom-domain-for-your-github-pages-site)
has the current record values and troubleshooting steps.

To publish the latest `development` website before merging a release to
`main`, run `./scripts/publish-web-preview` from the repository root. It pushes
a unique preview tag, which runs the same Pages deployment against that
`development` commit. Follow the **Publish website** run in GitHub Actions,
then open `https://oxbowapp.io`. This updates the public website while `main`
stays unchanged. After the release reaches `main`, a web change there deploys
automatically; **Run workflow** on `main` also publishes manually.

Build and serve the image with Docker Compose or copy `index.html`, `styles.css`, `oxbow-mark.png`, and the `.mjs` files to any static host. For a Docker deployment:

1. Choose a domain such as `viewer.example.org` and point its DNS A record at your server's public IP. Allow inbound ports 80 and 443.
2. On the server, run `docker compose up --build -d` from `web/`. The container listens on `127.0.0.1:8080` by default.
3. Configure an HTTPS reverse proxy on the host. For example, an existing host Caddy installation can use:

   ```caddyfile
   viewer.example.org {
     reverse_proxy 127.0.0.1:8080
   }
   ```

4. Open `https://viewer.example.org` and test a map link and spot link against an updated project backend.

Replace the example domain with yours. Set `WEB_BIND=0.0.0.0:8080` only when that port should be reachable directly. The supplied Caddyfile inside the image serves static files and sets security headers; use equivalent headers on another static host. Keep `Referrer-Policy: strict-origin-when-cross-origin` or another policy that lets the browser send a valid Referer to map tile providers. [OpenStreetMap's tile policy](https://operations.osmfoundation.org/policies/tiles/) requires this for websites. The viewer's domain can change without changing the project backend; update printed QR links if the viewer's domain changes.

Edit [`config.mjs`](config.mjs) to change or hide the **Get the app** link, which opens the repository README by default. The website uses pinned Leaflet 1.9.4 files from jsDelivr for the map, and each project supplies its own HTTPS map tile URL. A host needs outbound browser access to both; hosting the site does not proxy photos or tiles.

To generate a QR, encode the full website URL with `projectUrl` set to the project's public HTTPS base URL and `spotId` set to a published spot's UUID. Both parameter values must be URL encoded. Keep administrator secrets out of QR links. Printed QRs are specific to the project address in their query string; if that address changes, update the QR or keep an HTTPS redirect at the old address.

On Android, scanning the website QR opens this page. **Open in app** passes the same project and optional spot to Oxbow. A project already saved in the app opens immediately. A new project shows a confirmation before it is saved. If the app is not installed yet, use **Get the app**, install it, return to the viewer page, and tap **Open in app**. To make the QR open the installed app directly, configure a verified Android App Link for the chosen viewer domain and publish its asset links file. The app already accepts the same HTTPS query parameters for that later setup.

## Check a change

From `web/`, run `node --test test/*.test.mjs`. For a visual check, open a map link and a spot link on a phone-sized browser. Nearby spots share a numbered map marker; tap it to choose a spot. The viewer uses the project's default alignment method for ready photographs and originals for the baseline or unavailable aligned results. The slider becomes available after the spot's images finish loading. This avoids a blank image while scrubbing but can take longer for a large spot.
