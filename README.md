# DNS Tunnels

SlipGate and MasterDnsVPN in one Fly.io app, behind one DNS router on UDP 53.

فارسی: [README_FA.md](README_FA.md)

## You need

- A Fly.io organization on a **paid plan**. DNS needs a dedicated IPv4 (billed monthly); the free plan does not offer one.
- A domain whose DNS records you can edit.
- A Fly API token.

Railway is not supported: it has no public UDP.

## Deploy from GitHub

1. Settings → Secrets and variables → Actions → New repository secret: `FLY_API_TOKEN`.
2. Actions → **Deploy to Fly.io** → Run workflow. Give `app_name` and `domain` (the first time).
3. Open the app's logs. They list the DNS records to create (`A` and `NS`).

From a terminal: `FLY_APP_NAME=my-app SLIPGATE_DOMAIN=example.org bash deploy/fly-deploy.sh`

## Client settings

Both are printed in the logs (they contain passwords; keep them private). To show them again:

    fly ssh console -a my-app -C slipgate-links
    fly ssh console -a my-app -C masterdns-info

- **SlipGate:** import the `slipnet://` links.
- **MasterDnsVPN:** save the `masterdns-info` output as `client_config.toml`, and put your resolvers in `client_resolvers.txt` next to it. It opens a SOCKS proxy on `127.0.0.1:18000`.

## Settings

| Name | Default | Meaning |
|---|---|---|
| `SLIPGATE_DOMAIN` | required | Your domain |
| `SLIPGATE_USER` | `user1` | SlipGate user |
| `SLIPGATE_PASSWORD` | generated | 8-64 characters; kept on the volume |
| `SLIPGATE_DISABLE` | none | Tunnels to leave off, e.g. `soar,naive` |
| `SLIPGATE_NAIVE_DOMAIN` | the domain | Domain for NaiveProxy |
| `MASTERDNS` | `yes` | `no` turns MasterDnsVPN off |
| `MASTERDNS_DOMAIN` | `m.<domain>` | MasterDnsVPN subdomain |
| `MASTERDNS_ENCRYPTION` | `2` | 2 ChaCha20; 3, 4, 5 AES-GCM |
| `MASTERDNS_CONFIG` | none | Server settings, see below |
| `SLIPGATE_DNS_MTU` | `512` | Largest answer of dnstt and vaydns (512-1232) |
| `MASTERDNS_DOWNLOAD_MTU` | `220` | MasterDnsVPN download size, written into the client config (100-4000) |

`MASTERDNS_CONFIG` takes your own `server_config.toml` (paste the whole file), or only the settings you want to change, e.g. `LOG_LEVEL = "DEBUG"`. Add it as an Actions **variable** and deploy again. To go back to the defaults, set it to `none` and deploy. The domain, listen address, key file and encryption method stay as the project sets them; unknown names are ignored with a warning. A wrong value can keep the app from starting; the logs say why.

Tunnel users cannot reach the machine itself or private networks (Fly's 6PN included).

## What was tested

In a local container: MasterDnsVPN and dnstt carried traffic, private addresses were blocked, and keys survived a restart. On a live Fly app (queried by IP), large DNS answers were often lost on the way back; with the small default sizes above, 12 of 12 MasterDnsVPN and dnstt transfers passed (small files, so speed was not measured; other transports, slipstream included, not tested). **Not yet tested:** a real domain, networks inside Iran, and the other SlipGate transports in this image.

## Files

| Path | What it is |
|---|---|
| `app/` | Container start and firewall |
| `slipgate/` | `slipgate-links` |
| `masterdns/` | MasterDnsVPN setup and `masterdns-info` |
| `deploy/` | Fly.io deploy script |
| `Dockerfile`, `fly.toml` | Image and Fly settings |

## Credits

[SlipGate](https://github.com/anonvector/slipgate) (AGPL-3.0), [MasterDnsVPN](https://github.com/masterking32/MasterDnsVPN) (MIT).
