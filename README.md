# proxy-stack

A personal Telegram proxy (MTProto FakeTLS + Telegram WEB proxy) and a VPN (VLESS + Reality) on your own server, with one-command rotation of port, domain and IP. Optional: a Telegram bot for your friends and family, and a watcher that restarts the server when it breaks. [Русская версия](README.ru.md).

## What you get

| Project | Components | Link |
|---|---|---|
| Proxy | mtg (MTProto, FakeTLS); official WEB proxy (tproxy-server + MTProxy) | `tg://proxy?...`, `tg://webproxy?...` |
| VPN | Xray, VLESS + Reality | `vless://...` |

Everything listens on port 443 behind an SNI router; each domain also serves a small cover website with a real Let's Encrypt certificate.

Two ways to set it up:

| Level | Servers | What it does |
|---|---|---|
| 1 | one small server (Oracle `VM.Standard.E2.1.Micro`) | proxy + VPN |
| 2 | the same + a second server (Oracle `VM.Standard.A1.Flex`, ARM) | the second server watches the first: restarts it, starts it if stopped, gives it a new IP, tells you in Telegram |

Both levels fit into Oracle Cloud's Always Free resources (see below). Your AI agent (any agent that can run commands over SSH) can do the server part; you do the accounts and keys.

## Free server: Oracle Cloud Always Free

Facts below are quoted from Oracle's own pages (checked 20 Dec 2026). Anything not confirmed there is marked **not verified**.

| Question | Answer | Source |
|---|---|---|
| What is free | “All Oracle Cloud Infrastructure accounts (whether free or paid) have a set of resources that are free of charge in the home region of the tenancy, for the life of the account.” | [Always Free Resources][af] |
| Small AMD servers | “up to two Always Free VM instances using the VM.Standard.E2.1.Micro shape”: 1/8 OCPU (can burst), 1 GB memory, one public IP, “up to 50 Mbps network bandwidth via the internet” | [Always Free Resources][af] |
| ARM servers | VM.Standard.A1.Flex: “the first 1,500 OCPU hours and 9,000 GB hours per month for free … equivalent to 2 OCPUs and 12 GB of memory”; one or two instances | [Always Free Resources][af] |
| Disk | “a total of 200 GB of Block Volume storage” (boot and block volumes together); each boot volume is at least 47–50 GB, so about four servers at most | [Always Free Resources][af] |
| Traffic | “10 TB per month of outbound data” | [Always Free Resources][af] |
| Region | Always Free servers can be created **only in the home region**. “During sign-up, choose the home region carefully.” The home region cannot be changed later: “Oracle assigns your home region and you can't change it.” | [Free Tier][ft], [Managing Regions][mr] |
| Bank card | “For security purposes, most users need a mobile phone number and a credit card to create an account. Your credit card will not be charged unless you upgrade your account.” Not accepted: “debit cards with a PIN or virtual, single-use, or prepaid cards.” Oracle may place a temporary authorization hold that the bank removes in 3–5 days. | [Free Tier][ft], [FAQ][faq] |
| Without a card? | Oracle says “most users” need a card; how to sign up without one is not described. **Not verified** that it is possible. | — |
| Limits per person | “One Oracle Cloud Free Trial or Always Free account is permitted per person.” Free Trials “are not available to individual customer accounts in Brazil.” | [FAQ][faq] |
| Trial | US$300 of credits for up to 30 days on top of Always Free. After it, paid resources are reclaimed; Always Free ones stay. If you have more A1 capacity than 2 OCPU / 12 GB when the trial ends, all A1 instances are disabled and deleted after 30 days. | [Free Tier][ft], [FAQ][faq] |
| “Out of host capacity” | “a temporary lack of Always Free shapes in your home region”: try another availability domain or try again later; upgrading to Pay As You Go gives access to more resources. | [Always Free Resources][af], [FAQ][faq] |
| Idle servers | “Idle Always Free compute instances may be reclaimed by Oracle” if for 7 days CPU (95th percentile), network and (A1 only) memory are all under 20%. Whether this applies after an upgrade to Pay As You Go is **not verified**. | [Always Free Resources][af] |
| Port 25 | Outgoing e-mail on TCP 25 is blocked by default (use 465/587). | [Always Free Resources][af] |

**Pay As You Go (PAYG) — what it means.** You can upgrade at any time in the console (Upgrade link). “Oracle doesn't charge for Always Free resources after you upgrade, and will only charge you for resource usage above the Always Free limits.” “There is no option to downgrade your account.” “No minimums and no prepayment are required.” The risk: anything you create beyond the free limits (a bigger disk, more ARM cores, a paid shape, a third Micro) is billed to the card. People upgrade mostly to get past “out of host capacity” for ARM servers; this project does not need it. Oracle suggests compartment quotas to limit usage. Sources: [Always Free Resources][af], [FAQ][faq], [Free Tier][ft].

**Which region.** Choose it once, at sign-up. Practical advice (**not from Oracle**): pick a region close to your users but outside their country; ask around whether that region's Oracle subnets are reachable from where your users are; regions with several availability domains give more chances when capacity is short (A1 can be created in any of them, a Micro only in one).

[af]: https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm
[ft]: https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier.htm
[faq]: https://www.oracle.com/cloud/free/faq/
[mr]: https://docs.oracle.com/en-us/iaas/Content/Identity/regions/managingregions.htm

## What you do by hand

1. **Oracle account.** Sign up at oracle.com/cloud/free with e-mail, phone and a credit card; choose the home region carefully.
2. **Servers.** In the console: Compute → Instances → Create. Image Ubuntu 24.04; shape `VM.Standard.E2.1.Micro` (level 1). Level 2: one more, `VM.Standard.A1.Flex`, 1 OCPU / 6 GB is plenty. Add your SSH public key; note each server's public IP.
3. **Ports.** Networking → Virtual cloud networks → your VCN → subnet → Security List: allow TCP 80 and 443 from `0.0.0.0/0` (and 2053, 2083, 2087, 2096, 8443 if you want port rotation).
4. **Domains.** At duckdns.org sign in and create 5–10 subdomains; copy the token. (Or use your own domain in Cloudflare with an API token.)
5. **Telegram bot** (optional). In Telegram, @BotFather → `/newbot` → copy the token. Your numeric user id: @userinfobot.
6. **Oracle API key** (level 2, and for IP rotation). Profile → My profile → API keys → Add API key → download the private key; copy the shown configuration (tenancy OCID, user OCID, fingerprint, region). Also copy the OCID and compartment OCID of the Micro server (instance page).
7. **Optional:** OpenRouter key (complaint sorting in the bot), a mailbox with an app password (links by e-mail).

Keep keys and tokens in files with mode 600 on the servers. Do not paste them into chats with an AI agent: put them on the server yourself (e.g. `nano /root/duckdns.token`, then `chmod 600`), and tell the agent the file path.

## Level 1: one server, set up by your AI agent

Give your agent SSH access to the Micro server, put the DuckDNS token in `/root/duckdns.token` (`chmod 600`), and send it this text (fill in the angle brackets):

```text
Set up a personal Telegram proxy and VPN on my server with proxy-stack
(https://github.com/DaniilLuchkin/proxy-stack, read README.md first).

Server: ssh ubuntu@<SERVER_IP> -i <PATH_TO_SSH_KEY> (Ubuntu 24.04, Oracle E2.1.Micro).
Domains (DuckDNS): <a1.duckdns.org a2.duckdns.org a3.duckdns.org a4.duckdns.org a5.duckdns.org>
DNS token: already on the server in /root/duckdns.token (chmod 600). Do not print it.

Steps:
1. Check the OS, free memory and that ports 80 and 443 are reachable from outside.
2. Install, without questions:
   curl -fsSL https://raw.githubusercontent.com/DaniilLuchkin/proxy-stack/main/install.sh | sudo bash -s -- \
     --yes --components all --dns duckdns --dns-token-file /root/duckdns.token --domains "<DOMAINS>"
3. Run `sudo proxyctl status` and `sudo proxyctl check`; fix anything red, using README.md
   (Oracle Ubuntu images: the installer opens ports in iptables; the Security List is my job).
4. Send me the output of `sudo proxyctl links`.
Rules: do not put tokens or keys into files in git, chat messages or command lines; read them from files.
Do not change SSH settings or anything outside proxy-stack without asking me.
```

Then open the `tg://proxy` / `https://t.me/proxy` link in Telegram and import the `vless://` link into a VPN app (iPhone: Streisand, V2Box or Hiddify; Android: v2rayNG or Hiddify; computer: Hiddify). For other people, set up the bot (below) and invite them.

## Level 2: two servers, the second one watches the first

The ARM server checks the Micro every 2 minutes (`tools/oci-watch`, timer `proxy-watch.timer`): TCP to port 443 and, optionally, an HTTPS answer from the cover site. After 3 failed checks in a row it acts through the Oracle API, one step per 15 minutes until the Micro works again:

1. if the Micro is stopped — `START`;
2. `SOFTRESET` (reboot);
3. `RESET` (hard reboot);
4. with `WATCH_SWAP_IP=1` — a new public IP (the Micro updates its DNS itself within a minute);
5. then `RESET` again.

Every action and the recovery are sent to you in Telegram (any bot token, your chat id) and, if `mail` is set up, by e-mail. The same server runs IP rotation (`tools/oci-ip-swap`, `tools/oci-vpn-ip`), since a server cannot change its own only IP.

Do level 1 first. Then put on the ARM server, as root, with mode 600: the Oracle API private key (`/etc/proxy-watch/oci_api_key.pem`) and, for notifications, the bot token (`/etc/proxy-watch/tg.token`). Send your agent:

```text
Set up the watcher of proxy-stack (https://github.com/DaniilLuchkin/proxy-stack, README.md, "Level 2")
on my second server: ssh ubuntu@<ARM_IP> -i <PATH_TO_SSH_KEY> (Ubuntu 24.04, Oracle A1.Flex).
It watches my proxy server <PROXY_DOMAIN> and restarts it through the Oracle API.

Already on the ARM server (root, chmod 600): /etc/proxy-watch/oci_api_key.pem (Oracle API key),
/etc/proxy-watch/tg.token (Telegram bot token). Do not print them.
Oracle values (not secret): tenancy <OCID>, user <OCID>, fingerprint <aa:bb:...>, region <REGION>,
proxy instance <OCID>, its compartment <OCID>. My Telegram chat id: <ID>.

Steps:
1. sudo apt-get install -y git curl openssl jq; git clone the repo to /opt/proxy-stack.
2. Create /etc/proxy-watch/watch.env (root, chmod 600) with OCI_TENANCY_OCID, OCI_USER_OCID,
   OCI_FINGERPRINT, OCI_KEY_FILE=/etc/proxy-watch/oci_api_key.pem, OCI_REGION, OCI_INSTANCE_OCID,
   OCI_COMPARTMENT_OCID, WATCH_HOST=<PROXY_DOMAIN>, WATCH_PORTS="443",
   WATCH_URL=https://<PROXY_DOMAIN>/, WATCH_TG_TOKEN_FILE=/etc/proxy-watch/tg.token,
   WATCH_TG_CHAT=<ID>, WATCH_SWAP_IP=1.
3. /opt/proxy-stack/tools/oci-watch --config /etc/proxy-watch/watch.env --check  -> must say "healthy".
4. Check the Oracle API key without changing anything: make a signed GET of the instance with
   lib/oci.sh (source lib/common.sh, lib/oci.sh, the env file; oci_call GET /20160918/instances/$OCI_INSTANCE_OCID)
   and show me only its lifecycleState.
5. Copy systemd/proxy-watch.service and .timer to /etc/systemd/system, enable the timer,
   show `systemctl list-timers proxy-watch.timer` and the first run's journal.
Rules: never print, log or commit keys or tokens; do not restart my proxy server to test.
```

Notes: the Micro must not be idle by Oracle's rule above (a proxy in daily use usually is not; **not verified** for low traffic). Use one bot for the watcher and the proxy bot, or a separate one; the watcher only sends messages.

## Install by hand

Requirements: Ubuntu 24.04 server with a public IPv4 and root access; 1 GB RAM is enough (swap is created automatically); the WEB proxy needs x86_64. Domains: one per project plus spares for rotation (5–10). Open TCP 80 and 443 (and `PORT_POOL` ports for port rotation) in the provider's firewall.

```bash
curl -fsSL https://raw.githubusercontent.com/DaniilLuchkin/proxy-stack/main/install.sh | sudo bash
```

The installer asks what to install, which domains to use and how DNS is managed (`manual`, `duckdns`, `cloudflare`). Without questions:

```bash
echo 'YOUR_DUCKDNS_TOKEN' > /root/duckdns.token && chmod 600 /root/duckdns.token
curl -fsSL https://raw.githubusercontent.com/DaniilLuchkin/proxy-stack/main/install.sh | sudo bash -s -- \
  --yes --components all --dns duckdns --dns-token-file /root/duckdns.token \
  --domains "a1.duckdns.org a2.duckdns.org a3.duckdns.org a4.duckdns.org a5.duckdns.org"
```

Nothing is hard-coded: domains, tokens and keys are given at install time or generated, and stay on the server (`/etc/proxy-stack`, `/var/lib/proxy-stack`, mode 600).

## Use

```bash
proxyctl links                  # current links
proxyctl status                 # domains, ports, services, recent events
proxyctl check                  # certificates and end-to-end checks
proxyctl rotate port proxy|vpn  # next port from PORT_POOL
proxyctl rotate domain proxy|vpn
proxyctl domains add new1.example new2.example
```

**IP rotation (Oracle Cloud).** A server loses internet access while its only public IP is replaced, so the swap runs from another machine: `tools/oci-ip-swap --config oci.env`. The server notices its new IP within a minute and updates DNS and its configs by itself.

**Hung services.** A timer (`proxy-stack-health.timer`, every 2 minutes) checks that each service answers, not only that it runs: HAProxy (TCP on 443), Caddy (TLS + HTTP), mtg and Xray (a real TLS request through them, which they pass to the cover site), the WEB proxy (`/readyz`) and MTProxy, and the bot (it touches a heartbeat file after every Telegram poll). After 2 failed checks in a row the service is restarted; at most 3 restarts per service per hour, then only a message. The owner gets each restart and recovery from the bot (if installed). `sudo proxyctl health --check` only reports. Settings in `/etc/proxy-stack/config.env`: `HEALTH_FAILS=2`, `HEALTH_MAX_RESTARTS=3`. It is installed by `proxyctl install` (run it again after an update).

**Watcher (level 2).** `tools/oci-watch --config watch.env` — one check and, if needed, one recovery step; `--check` only reports. Settings are described at the top of `lib/watch.sh`; timer example: `systemd/proxy-watch.service`, `systemd/proxy-watch.timer`.

**Separate IP for the VPN (Oracle Cloud).** So that blocking one IP does not take down both projects, the VPN can get its own public IP on the same server: a secondary private IP on the same network card plus a *reserved* public IP (free in Oracle Cloud; limit 50 per region).

```bash
# on the machine with the OCI API key (same oci.env as above)
tools/oci-vpn-ip --config oci.env           # creates them if missing; prints private=... public=...
# on the server, once
sudo proxyctl vpn-ip enable <private-ip>    # brings the IP up at boot, splits HAProxy, repoints the VPN domain
# VPN IP rotation later
tools/oci-vpn-ip --config oci.env --swap    # the server follows within a minute
```

VLESS links do not change (they use the domain). `proxyctl vpn-ip disable` moves the VPN back to the main IP.

After each rotation, executables in `/etc/proxy-stack/hooks.d/` are called with the event name and the path to `links.json` (the Telegram bot and mail notifications below use this).

## Telegram bot and e-mail (optional)

Without this module everything works as before. With it:

- people join by a personal one-time invitation from the owner (`/invite <name>` in the bot) or are listed in the optional allowlist file; they get links (`/links`, or `/proxy`, `/web`, `/vpn` separately) and report problems (`/broken <text>`, any message, or the buttons “Proxy / WEB proxy / VPN does not work”, “Nothing works” under the links: a press is a complaint about that service, then the bot asks for a short description, which goes to the same sorting; a second press within 10 minutes only gets “Complaint already received”; presses and text share `COMPLAINTS_PER_HOUR` per person, and rotations from complaints are limited to `COMPLAINTS_PER_HOUR` per hour for everyone together);
- a complaint is sorted by an LLM (by default DeepSeek V4.1 Flash via OpenRouter) into exactly one of: `rotate_port_proxy`, `rotate_port_vpn`, `rotate_domain_proxy`, `rotate_domain_vpn`, `none`, `need_ip`, `escalate`. Rotations run at once (the rate limit `ROTATE_MIN_INTERVAL` still applies); `need_ip` and `escalate` go to the owner, nothing is run. The text is never executed; any other answer becomes `escalate`;
- anyone else gets no links, addresses or commands. A plain `/start` gets one message: what this bot is (a private proxy/VPN, by the owner's invitation), the “build the same server” text with `PROJECT_URL`, and a “Request access” button. After the button the person writes who they are in one message; the owner gets it as plain text (name, @username, id, text cut to 500 characters) and decides, e.g. with `/invite`. One request per account per 24 h (a second press: “Request already sent”), at most `ACCESS_REQUESTS_PER_HOUR` (default 5) in total per hour, private chats only. Everything else from strangers gets no answer; invitation links are checked as before, with a limit on attempts; complaints are limited per user per hour; everything is journalled (`/var/lib/proxy-stack-bot/journal.jsonl`);
- the owner (separate ID) is a participant too (links, `/email`, broadcasts; a complaint only via `/broken`, free text is not one), is told about every complaint, rotation, join and refused invitation, and has `/admin` (owner commands), `/status`, `/rotate port|domain proxy|vpn`, `/broadcast`, `/invite`, `/invites`, `/uninvite`, `/users`, `/revoke`. `/help` shows participants their commands and the owner both lists; the command menu is set per chat (`setMyCommands` with a chat scope), so strangers see none;
- after every rotation (and IP change) a hook in `/etc/proxy-stack/hooks.d/` sends the new links to every user (invited and from the file) by Telegram and by e-mail (plain SMTP, any mailbox).

The bot runs as its own unprivileged user (Python standard library, ~25 MB). It can start only four systemd units (`proxy-stack-action@rotate_*`) and read `proxyctl links --json` / `status` (sudo rules in `/etc/sudoers.d/proxy-stack-bot`).

Files on the server, owned by root, `chmod 600`, never in the repository:

`/etc/proxy-stack/bot.env`

```ini
# Telegram: token from @BotFather; your own numeric user id (owner)
BOT_TOKEN=
BOT_OWNER_ID=
# ru or en
BOT_LANG=ru
# LLM for complaints: any OpenAI-compatible API; empty key = every complaint goes to the owner
# OpenRouter key from openrouter.ai/settings/keys (OPENROUTER_API_KEY= also works)
LLM_API_KEY=
LLM_BASE_URL=https://openrouter.ai/api/v1
LLM_MODEL=deepseek/deepseek-v4.1-flash-1214
# optional: sent to OpenRouter as HTTP-Referer (app attribution); empty = not sent
LLM_APP_URL=
# optional: link in the "build the same server" message (/start, /diy); a fork puts its own; only https://
PROJECT_URL=https://github.com/DaniilLuchkin/proxy-stack
# SMTP; empty SMTP_HOST = no e-mail. 465 = SSL, 587 = STARTTLS
SMTP_HOST=
SMTP_PORT=465
SMTP_SECURITY=ssl
SMTP_USER=
SMTP_PASSWORD=
SMTP_FROM=
MAIL_SUBJECT=
# optional
COMPLAINTS_PER_HOUR=5
NOTIFY_USERS_ON_IP_CHANGE=yes
# invitations: validity in hours; attempts per hour by one unknown person (x6 in total)
INVITE_TTL_HOURS=72
INVITE_ATTEMPTS_PER_HOUR=5
# access requests from strangers ("Request access" after /start): in total per hour
ACCESS_REQUESTS_PER_HOUR=5
# personal VPN keys: one VLESS UUID per participant (no = everyone shares one link)
VPN_PERSONAL_KEYS=yes
# complaints by e-mail: the bot reads its own mailbox (IMAP); user/password default to SMTP_USER/SMTP_PASSWORD
IMAP_ENABLED=no
IMAP_HOST=imap.gmail.com
IMAP_PORT=993
IMAP_FOLDER=INBOX
IMAP_INTERVAL=120
# only mail that passed DMARC (or SPF and DKIM) at the receiving server counts
IMAP_REQUIRE_AUTH=yes
```

`/etc/proxy-stack/allowlist` — **optional** (`bot install` creates it empty): one person per line: Telegram user id (or `-`), e-mail (or `-`), name. Useful for people who will not use the bot (e-mail only, `-` as id).

```text
# telegram_id  email  name
```

```bash
sudo proxyctl bot install      # checks the files, creates the user, unit, sudo rules and the hook
sudo proxyctl bot check        # LLM: key, model id listed at <LLM_BASE_URL>/models, one test complaint
sudo proxyctl bot broadcast    # sends the current links to everyone now (tests Telegram and SMTP)
sudo proxyctl bot remove       # bot.env, allowlist and users.json are kept
```

**How links look.** Links are always plain text (no formatting, buttons or link previews): a short title and the link on the next line — “Proxy” `https://t.me/proxy?server=…&port=…&secret=…` (Telegram makes it clickable), “WEB proxy” `tg://webproxy?…`, “VPN” `vless://…`. `/start` (and joining by invitation) sends four messages: what the bot is; the links, each with a short how-to (proxy: tap → Connect; WEB proxy: tap or send to Saved Messages and tap, works in Telegram Desktop, not yet in every mobile version; VPN: app — iPhone/iPad Streisand, V2Box or Hiddify, Android v2rayNG or Hiddify, computer Hiddify — and “+” → import from clipboard); the commands this person can use (the owner also gets a pointer to `/admin`); “Build the same server for yourself” — that the same proxy and VPN can be set up simply and for free on one's own server (Oracle Cloud Always Free) and shared with family and friends, with a link to this guide (`PROJECT_URL`). The bot cannot tell when a person has actually connected, so this message always comes fourth; `/diy` sends it again. `/proxy`, `/web`, `/vpn` send one link with its how-to; `/links` and the broadcast after a rotation send the links only, plus one line pointing to the how-tos. E-mails carry the same links.

**Inviting people.** In a chat with the bot, the owner sends `/invite Anna`. The bot answers with a link `https://t.me/<bot>?start=<code>` (the bot's name comes from Telegram, `getMe`). Forward it to that person only. When they open it and press Start, the bot checks the code, adds their Telegram id, sends the links at once and offers e-mail delivery (send an address, `/skip`, or later `/email address`; `/email -` removes it).

- Codes: 144 random bits, one use, valid `INVITE_TTL_HOURS` (72 h by default); only their SHA-256 is stored, in `/var/lib/proxy-stack-bot/users.json` (`chmod 600`, written by the bot only).
- A used, cancelled, expired or unknown code gets a polite refusal, and the owner is told who tried. Unknown people have `INVITE_ATTEMPTS_PER_HOUR` attempts per hour (six times that in total); everything else they send is ignored.
- `/invites` — open invitations with a short id; `/uninvite <id or code>` — cancel one.
- `/users` — name, id, e-mail, date (invited) or `allowlist`; `/revoke <id or name>` — the bot stops answering that person and stops sending them links. Links they already have work until the next rotation (`/rotate domain …` if needed). People from the allowlist file are removed by editing the file and `sudo systemctl restart proxy-stack-bot`.

**Complaints by e-mail.** With `IMAP_ENABLED=yes` the bot reads unread mail in its own mailbox every `IMAP_INTERVAL` seconds (IMAP over TLS; the same Gmail address and app password as for sending; in Gmail, IMAP is on by default for new accounts — check Settings → Forwarding and POP/IMAP). A message counts only if its `From` is the e-mail of a participant (`/email`, allowlist) and the receiving server confirmed it (DMARC, or SPF and DKIM — `IMAP_REQUIRE_AUTH`); subject + new text (quotes and signature cut, up to 2000 characters) go to the same sorting as Telegram complaints, with the same limit per person (`COMPLAINTS_PER_HOUR`, shared with Telegram). The answer goes back by e-mail. Handled messages are marked read; mail from anyone else is left untouched and unanswered; auto-replies are marked read and never answered.

**Personal VPN keys.** Every participant (and the owner) gets an own Xray client UUID, so their VPN link is personal: `/links`, `/vpn`, `/start`, broadcasts and e-mails carry it. The bot keeps the keys in `users.json` (`"vpn"`); root reads them when it renders the Xray config (`proxyctl bot-action vpn_keys`, the one extra unit the bot may start). A key is handed out only after Xray has accepted it. `/revoke` removes only that person's key and reloads Xray — nobody else's link changes (a reload drops open VPN connections for a second). Moving over:

1. after the update: `sudo proxyctl bot install` (new sudo rule), then `sudo systemctl restart proxy-stack-bot` — keys are created and Xray reloaded;
2. the owner sends `/vpnkeys`: everyone gets their personal VPN link (Telegram and e-mail) — never automatic;
3. once people have switched: `sudo proxyctl vpn-keys shared off` — the old shared link (`proxyctl links`) stops working (`shared on` brings it back).

`VPN_PERSONAL_KEYS=no` in bot.env turns the feature off (everyone gets the shared link).


LLM: the model is a pinned dated release (not `-latest`, which moves, and not `:free`, which is rate-limited). To use DeepSeek directly instead of OpenRouter: `LLM_BASE_URL=https://api.deepseek.com`, `LLM_MODEL=deepseek-flash`, `LLM_API_KEY` from platform.deepseek.com. Requests to OpenRouter carry only the neutral header `X-Title: proxy-stack bot`; `HTTP-Referer` only if you set `LLM_APP_URL`. Nothing about the owner. If the provider rejects JSON mode, the request is repeated without it; anything that is not one of the actions becomes `escalate`.

Numeric Telegram ids are needed only for the allowlist file (the person writes to @userinfobot). The bot can message a person only after they have pressed Start in it, which an invitation link does.

Simplest free mail: a separate Gmail account with 2-step verification and an app password (`SMTP_HOST=smtp.gmail.com`, `SMTP_PORT=465`, `SMTP_USER` = the address, `SMTP_PASSWORD` = the 16-character app password). Any other mailbox with SMTP works the same way. Oracle Cloud blocks outgoing port 25, not 465/587.

## Development

```bash
tests/fetch-bins.sh /tmp/bin                 # pinned caddy, mtg, xray (checksums verified)
TEST_BIN_DIR=/tmp/bin tests/unit.sh          # functions and generated configs
sudo TEST_BIN_DIR=/tmp/bin tests/chain.sh    # HAProxy -> mtg / Xray Reality / Caddy, locally
python3 -m unittest discover -s tests       # bot: classifier, invitations, allowlist, hook (no network)
```
