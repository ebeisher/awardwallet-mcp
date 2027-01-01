# Pull-only Ubuntu deployment

The installer is intentionally manual once; subsequent **reviewed and merged changes to main** are pulled automatically. Only enable it for your own trusted repository. Protect main from direct pushes, force pushes and unreviewed contributions; a public fork must not run untrusted pull-request code on this server. The updater itself is installed outside the checkout and is not automatically replaced.

Prerequisites: an existing healthy Supergateway systemd unit, a writable local AwardWallet MCP bundle, Node >=20.10, npm, git, curl, Python 3, flock and a readable gateway API-key file. No SSH inbound port, GitHub token or AwardWallet API key is needed by the updater. Build commands run as the account installing the updater; restrict access to that account and protect the trusted main branch. Do not run as root.

Install the three files from a reviewed commit:
```sh
mkdir -p ~/.local/bin ~/.config/systemd/user ~/.config/awardwallet-deploy
install -m 755 awardwallet-auto-update.sh ~/.local/bin/awardwallet-auto-update
install -m 644 awardwallet-auto-update.service awardwallet-auto-update.timer ~/.config/systemd/user/
umask 077
nano ~/.config/awardwallet-deploy/config
```

Example config (replace values with verified actual paths and service name; use absolute paths rather than shell variables):
```ini
AW_DEPLOY_REPO=https://github.com/YOUR_GITHUB_NAME/awardwallet-mcp.git
AW_DEPLOY_SCOPE=user
AW_DEPLOY_SERVICE=awardwallet-gateway.service
AW_DEPLOY_BUNDLE=/home/YOUR_USER/mcp/awardwallet-mcp/dist/awardwallet-mcp.mjs
AW_DEPLOY_GATEWAY_KEY_FILE=/home/YOUR_USER/.config/awardwallet-mcp/gateway-key
AW_DEPLOY_HEALTH_URL=http://127.0.0.1:8000/mcp
```
If Node is installed through nvm, set PATH in the file to the actual Node bin directory followed by /usr/local/bin:/usr/bin:/bin. If the gateway uses a system-wide service, use AW_DEPLOY_SCOPE=system only after arranging narrowly scoped noninteractive permission for that exact systemctl unit (do not grant arbitrary sudo). If the gateway was started manually, migrate it into a managed service first.

Once configured, run an initial deployment and inspect the journal before enabling the timer:
```sh
systemctl --user daemon-reload
systemctl --user start awardwallet-auto-update.service
journalctl --user -u awardwallet-auto-update.service -n 60 --no-pager
systemctl --user enable --now awardwallet-auto-update.timer
systemctl --user list-timers awardwallet-auto-update.timer
```
For a user manager to run when logged out, enable linger for the relevant user if your administrator approves. Disable updates with `systemctl --user disable --now awardwallet-auto-update.timer`. The updater compares the current main SHA with its last successful deployment, builds in staging, tests before switching a single bundle, restarts only the configured unit, checks actual MCP initialization over loopback, and attempts to restore the previous bundle on failure. It logs to the user journal and skips a failed deployed SHA until reviewed or superseded. Clear `~/.local/state/awardwallet-deploy/failed-sha` only after diagnosing a failed deployment. A successful initialize checks transport and server startup; verify business API data using an authenticated read-only MCP tool after the first deploy. It deliberately does not edit credentials, the local Git working tree, gateway or tunnel configuration.
