<p align="center"><b>English</b> · <a href="README_FA.md">فارسی</a></p>

# Rebecca Node on Railway

A **Rebecca node and nothing else**, ready to deploy on Railway: [rebecca-node](https://github.com/rebeccapanel/rebecca-node) and the Xray it runs, on Alpine Linux. No panel and no BackPack tunnel. Your own [Rebecca panel](https://github.com/rebeccapanel/Rebecca) (for example on your Iran server) connects to the node directly, through a Railway TCP Proxy.

> This branch (`claude/rebecca-node`) is meant to be deployed on its own. **Do not merge it into `main`**: that would remove the BackPack + 3x-ui project.

```text
Rebecca panel ──▶ Railway TCP Proxy (xxxx.proxy.rlwy.net:11105) ──▶ rebecca-node :62050 ──▶ Xray
```

## Setup

You need a running Rebecca panel. **The panel connects to the node**, not the other way round.

**1. Add the node in your panel.** **Nodes → Add Node**: give it a name. You get the address and the control port in step 4, so for now any value will do (for example `127.0.0.1` and `62050`). After saving, copy the whole **Node install bundle**: a certificate and a private key, from the first `-----BEGIN` line to the last `-----END` line.

**2. Deploy on Railway** from this repository (or your fork), and in the service's **Settings → Source** choose the branch `claude/rebecca-node`.

**3. Add one variable** (**Variables → New Variable**): name `REBECCA_NODE_BUNDLE`, value: the whole bundle. Several lines are fine, and so is a value whose lines got joined when pasting.

**4. Open the node's port.** **Settings → Networking → TCP Proxy**, enter `62050`, and redeploy. The log then shows:

```text
[rebecca-node] install bundle taken from REBECCA_NODE_BUNDLE
[rebecca-node] starting rebecca-node 1.8.0 on port 62050
[rebecca-node] In your Rebecca panel give this node the address xxxx.proxy.rlwy.net and the control port 11105.
```

**5. In your panel** set the node's **address** and **control port** to those values (the port Railway gave, not `62050`) and press reconnect. The node should show as **connected**.

**6. Let your users in.** The steps above only connect the panel. Users must reach an inbound from outside too:

- In the panel, create an inbound with the **WebSocket** transport and no TLS, listening on `0.0.0.0`, on a free port such as `2002` (not `62050` or `62051`).
- In Railway: **Settings → Networking → Generate Domain**, target port `2002`.
- In that inbound's **host**: address = the Railway domain, port `443`, security **TLS**, SNI and Host = the same domain.

Inbounds are part of the panel's core configuration: every node that uses the same configuration runs them.

**Optional: a volume.** Attach a Railway Volume with the mount path `/var/lib/rebecca-node`. The node then keeps its last configuration across redeploys and can start Xray while the panel is unreachable. Without it, the node waits for the panel to send the configuration again.

## Variables

| Variable | Required | Meaning |
|---|---|---|
| `REBECCA_NODE_BUNDLE` | Yes (with a volume: at least the first time) | The **Node install bundle** your panel gives for this node, whole. **Keep it secret.** If you generate a new certificate in the panel, update the variable and redeploy |

Variables of the BackPack project (`TUNNEL_LINK`, `XRAY_PANEL`, `PANEL_PATH`, `PANEL_PASSWORD`, `REBECCA_NODE_PUBLIC`) are ignored here; you can delete them.

## Troubleshooting

| What you see | Cause and fix |
|---|---|
| `NOT STARTED: REBECCA_NODE_BUNDLE is not set` | Add the variable and redeploy |
| `NOT STARTED: REBECCA_NODE_BUNDLE cannot be used` | The text is incomplete. Paste both the `CERTIFICATE` and the `PRIVATE KEY`, each from its `-----BEGIN` line to its `-----END` line |
| `Make port 62050 reachable from the panel` | There is no TCP Proxy yet, or the service was not redeployed after adding it |
| `the Railway TCP Proxy points at port …` | Change the TCP Proxy's port to `62050` |
| Panel: connection timeout | Are the node's address and control port the ones in the log? From the panel's server run `timeout 5 bash -c '</dev/tcp/ADDRESS/PORT' && echo open \|\| echo closed`. If it says `closed` while the service is running, the path from that server to Railway is probably blocked |
| Panel: TLS / certificate error | The variable holds another node's bundle, or an old one |
| The log shows messages about BackPack or a tunnel | Railway is deploying another branch: choose `claude/rebecca-node` in **Settings → Source** |

## Notes

- Port `62050` is visible on the internet, but the node only lets in a client that holds this node's certificate and key (mutual TLS). Xray's API stays on `127.0.0.1`.
- The panel reads the users' traffic from the node every few seconds. **Traffic the panel has not read yet is lost when the node restarts or is redeployed** (rebecca-node does not save it when it stops). If only the panel is away, it is counted later.
- The node numbers its usage reports, and the panel ignores a number it has already seen. When there is no saved data (a redeploy without a volume, or a new volume) the numbering starts from the current time, so the new traffic is still counted. Attaching a volume is therefore not needed for usage counting.
- Do not use the node's **reboot, restart service and update service** buttons in the panel; they are meant for ordinary servers. To update, change the versions in `Dockerfile` and the checksums in `rebecca.sha256`.
- Per-user speed and IP limits and non-Xray protocols (OpenVPN, WireGuard, …) are **not expected** to work in this container.
- Pinned versions: rebecca-node `v1.8.0`, Xray `v26.5.9` (tested with panel `v1.9.5`).
- Fly.io is not set up in this branch.

## License

This repository does not redistribute these programs; the build downloads them from their official sources. **rebecca-node** is under AGPL-3.0, **Xray-core** under MPL-2.0; **Alpine Linux**, Python and tini have their own licenses.
