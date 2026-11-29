#!/usr/bin/env python3
"""Runs rebecca-node in this container (XRAY_PANEL=rebecca, supervisord program "rebecca-node").

No panel runs here. The Rebecca panel is on another server (usually the Iran one) and connects
to this node on port 62050, through the BackPack tunnel or directly. The node runs Xray with the
inbounds and users that the panel sends.

Variables:
    REBECCA_NODE_BUNDLE  the "Node install bundle" the panel shows for this node, whole: its
                         CERTIFICATE and its PRIVATE KEY. It is saved in the volume, so removing
                         the variable later changes nothing; set it again when the panel gives a
                         new one.
    REBECCA_NODE_PUBLIC  true: no tunnel. Port 62050 accepts connections from outside (on Railway
                         through a TCP Proxy). The node only lets in a client holding the key of its
                         bundle (mutual TLS). Default: false, local connections only.

Everything the node keeps is under /var/lib/rebecca-node, a link to /etc/x-ui/rebecca-node.
"""
import os
import re
import ssl
import sys
import time

DATA = "/var/lib/rebecca-node"
CERT = DATA + "/ssl_cert.pem"   # these two are also the node's default paths
KEY = DATA + "/ssl_key.pem"
NODE_BIN = "/opt/rebecca/node/rebecca-node"
NODE_VERSION_FILE = "/opt/rebecca/node/VERSION"
XRAY_DIR = "/opt/rebecca/xray"
PORT = 62050       # the panel connects here
API_PORT = 62051   # Xray's API, used by the node itself
PAUSE = 60         # seconds before supervisord tries again after a problem with the variable

PEM_BLOCK = re.compile(r"-----BEGIN ([A-Z0-9 ]+?)-----(.*?)-----END \1-----", re.S)


def say(msg):
    print("[rebecca-node] " + msg, flush=True)


def give_up(msg):
    say(msg)
    time.sleep(PAUSE)
    sys.exit(1)


def pem(label, body):
    lines = "\n".join(body[i:i + 64] for i in range(0, len(body), 64))
    return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (label, lines, label)


def split_bundle(text):
    """(certificate, private key) as clean PEM, whatever happened to the line breaks.

    A variable field may keep them, turn them into spaces or into a literal \\n, or drop them."""
    cert = key = None
    for label, body in PEM_BLOCK.findall(text.replace("\\r", "").replace("\\n", "\n")):
        body = "".join(body.split())
        if label == "CERTIFICATE" and cert is None:
            cert = pem(label, body)
        elif label.endswith("PRIVATE KEY") and key is None:
            key = pem(label, body)
    if cert is None or key is None:
        raise ValueError("it must hold both the CERTIFICATE and the PRIVATE KEY, each from its "
                         "-----BEGIN line to its -----END line")
    return cert, key


def write_private(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)


def check_pair(cert_file, key_file):
    # Fails if either file is damaged or they do not belong together. The empty password keeps
    # an encrypted key from asking for one.
    ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(cert_file, key_file,
                                                            password=lambda: "")


def save_bundle(text):
    cert, key = split_bundle(text)
    write_private(CERT + ".new", cert)
    write_private(KEY + ".new", key)
    try:
        check_pair(CERT + ".new", KEY + ".new")
    except (ssl.SSLError, ValueError) as err:
        os.remove(CERT + ".new")
        os.remove(KEY + ".new")
        raise ValueError("the certificate or the key is damaged, or they are not a pair (%s)"
                         % err) from None
    os.replace(CERT + ".new", CERT)
    os.replace(KEY + ".new", KEY)


def prepare():
    # DATA is a link into the volume, so create what it points to.
    target = os.path.realpath(DATA)
    os.makedirs(target, mode=0o700, exist_ok=True)
    os.chmod(target, 0o700)

    bundle = os.environ.get("REBECCA_NODE_BUNDLE", "").strip()
    if bundle:
        try:
            save_bundle(bundle)
        except ValueError as err:
            give_up("NOT STARTED: REBECCA_NODE_BUNDLE cannot be used: %s. Copy the whole "
                    "'Node install bundle' of this node from the Rebecca panel." % err)
        say("install bundle taken from REBECCA_NODE_BUNDLE")
    elif os.path.isfile(CERT) and os.path.isfile(KEY):
        say("REBECCA_NODE_BUNDLE is not set: using the bundle saved in the volume")
    else:
        give_up("NOT STARTED: REBECCA_NODE_BUNDLE is not set. In your Rebecca panel add a "
                "node, put its 'Node install bundle' in this variable and redeploy.")


def wants_public():
    value = os.environ.get("REBECCA_NODE_PUBLIC", "").strip().strip("\"'").strip().lower()
    if value in ("", "0", "false", "no", "off"):
        return False
    if value in ("1", "true", "yes", "on"):
        return True
    give_up("NOT STARTED: REBECCA_NODE_PUBLIC must be true or false.")


def how_to_connect(public):
    # Railway sets these three when the service has a TCP Proxy.
    proxied, domain, port = (os.environ.get("RAILWAY_TCP_" + name, "")
                             for name in ("APPLICATION_PORT", "PROXY_DOMAIN", "PROXY_PORT"))
    if not public:
        say("Forward port %d in the tunnel on the Iran server, and point the node in the panel "
            "at it." % PORT)
        if proxied == str(PORT):
            say("NOTE: a Railway TCP Proxy points at port %d, but the node accepts local "
                "connections only. To use the proxy, set REBECCA_NODE_PUBLIC=true." % PORT)
    elif proxied == str(PORT) and domain and port:
        say("In your Rebecca panel give this node the address %s and the control port %s."
            % (domain, port))
    else:
        if proxied and proxied != str(PORT):
            say("NOTE: the Railway TCP Proxy points at port %s, not %d." % (proxied, PORT))
        say("Make port %d reachable from the panel (Railway: Settings > Networking > TCP Proxy, "
            "port %d, then redeploy) and give the panel the address and port you get."
            % (PORT, PORT))


def run():
    public = wants_public()
    host = "0.0.0.0" if public else "127.0.0.1"
    prepare()
    with open(NODE_VERSION_FILE) as f:
        version = f.read().strip()
    # A clean environment on purpose: a stray SSL_CERT_FILE or XRAY_* variable would change
    # which certificates and files the node and Xray use, and neither needs the private key
    # in its environment.
    env = {name: os.environ[name] for name in ("PATH", "HOME", "TZ") if name in os.environ}
    env.update(
        REBECCA_DATA_DIR=DATA,
        SERVICE_HOST=host,
        SERVICE_PORT=str(PORT),
        XRAY_API_HOST="127.0.0.1",
        XRAY_API_PORT=str(API_PORT),
        SSL_CLIENT_CERT_FILE=CERT,
        XRAY_EXECUTABLE_PATH=XRAY_DIR + "/xray",
        XRAY_ASSETS_PATH=XRAY_DIR,
        NODE_VERSION=version,
    )
    say("starting rebecca-node %s on %s:%d" % (version, host, PORT))
    how_to_connect(public)
    os.execve(NODE_BIN, [NODE_BIN], env)


if __name__ == "__main__":
    try:
        run()
    except Exception as err:   # one readable line in the log instead of a traceback
        give_up("could not start: %s" % err)
