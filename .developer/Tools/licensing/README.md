# Remote device licenses

The owner manages licenses through their Cloudflare account. End users only receive the Mac app and a key. A working internet connection is required. Previous local releases continue to use their local registry.

## Deploy once

From this directory, with Node.js and npm installed:

```sh
npx wrangler@4 login
npx wrangler@4 d1 create ezgame-access
cp wrangler.toml.example wrangler.toml
```

Put the returned database ID in wrangler.toml. Then run:

```sh
npx wrangler@4 d1 execute ezgame-access --remote --file schema.sql
npx wrangler@4 deploy
```

Wrangler prints your HTTPS workers.dev address. Open the Cloudflare dashboard to complete workers.dev setup if requested. Return to the .developer directory and use your own endpoint:

```sh
AUTOMATON_REGISTRY_URL=https://ezgame-access.YOUR-SUBDOMAIN.workers.dev/v1/verify ./build-gui.sh
cd ..
ditto -c -k --keepParent EZGame.app ../EZGame-remote.zip
```

Distribute this new ZIP. No local registry is needed.

## Manage keys

From the licensing directory, using your Wrangler login:

```sh
python3 manage.py add tester1
python3 manage.py list
python3 manage.py remove tester1
```

Give the generated key directly to its tester before first use. The first successful activation binds it to the built-in en0 interface's MAC and the Mac's platform UUID. The service stores hashes. Each MAC and each machine can have one active key. A second Mac is denied. Deleting a key frees the device for a newly issued key. Active sessions recheck every 30 seconds and stop if verification fails. To move a tester to a replacement Mac, remove their old key and issue a new one. The worker has no public administrative endpoint. You can also inspect and delete records in Cloudflare's D1 dashboard.

Hardware identifiers are supplied by the app. This check controls normal app use and does not attest a modified client. Macs without a built-in en0 hardware address cannot activate this build.
