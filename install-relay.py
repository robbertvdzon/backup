"""Install or reload the mailbox as a macOS LaunchAgent for this user."""

import argparse
from ipaddress import IPv4Address
import os
from pathlib import Path
import plistlib
import secrets
import string
import subprocess
import sys


LABEL = "local.backup.relay"
PORT = 8765


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lan_ip", type=IPv4Address, help="This Mac's home network IPv4 address")
    parser.add_argument("--new-invite", action="store_true", help="Replace the current invitation link")
    parser.add_argument("--download", type=Path, help="Optional macOS app zip to share on the private URL")
    args = parser.parse_args()
    if not args.lan_ip.is_private or args.lan_ip.is_unspecified or args.lan_ip.is_loopback:
        parser.error("Use this Mac's private LAN address.")
    if args.download is not None and not args.download.is_file():
        parser.error("The download file does not exist.")

    os.umask(0o077)
    library = Path.home() / "Library"
    state_dir = library / "Application Support" / "BackupRelay"
    state_dir.mkdir(parents=True, exist_ok=True)
    token_file = state_dir / "invite-token"
    if args.new_invite or not token_file.exists():
        alphabet = string.ascii_lowercase + "23456789"
        token = "".join(secrets.choice(alphabet) for _ in range(8))
        pending_token = token_file.with_suffix(".new")
        pending_token.write_text(token + "\n", encoding="utf-8")
        pending_token.replace(token_file)

    agent_dir = library / "LaunchAgents"
    agent_dir.mkdir(exist_ok=True)
    plist_path = agent_dir / (LABEL + ".plist")
    domain = f"gui/{os.getuid()}"
    subprocess.run(
        ["/bin/launchctl", "bootout", f"{domain}/{LABEL}"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    agent = {
        "Label": LABEL,
        "ProgramArguments": [
            sys.executable,
            str(Path(__file__).resolve().with_name("relay.py")),
            "--bind", str(args.lan_ip),
            "--port", str(PORT),
            "--state-dir", str(state_dir),
        ],
        "KeepAlive": True,
        "Umask": 0o077,
        "StandardErrorPath": str(state_dir / "relay.log"),
    }
    if args.download is not None:
        agent["ProgramArguments"].extend(["--download", str(args.download.resolve())])
    with plist_path.open("wb") as file:
        plistlib.dump(agent, file)
    subprocess.run(["/bin/launchctl", "bootstrap", domain, str(plist_path)], check=True)
    token = token_file.read_text(encoding="utf-8").strip()
    print(f"http://{args.lan_ip}:{PORT}/{token}/")


if __name__ == "__main__":
    main()
