"""Unit tests for modules/bot/bot.py (no network: Telegram, the LLM API, SMTP and proxyctl are faked).

Run: python3 -m unittest discover -s tests -p 'test_*.py'
"""

import importlib.util
import json
import os
import re
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("bot", ROOT / "modules" / "bot" / "bot.py")
bot = importlib.util.module_from_spec(SPEC)
sys.modules["bot"] = bot
SPEC.loader.exec_module(bot)

OWNER, ALICE, BOB, STRANGER = 1000, 1001, 1002, 9999


class FakeTelegram:
    def __init__(self):
        self.sent = []
        self.markups = []
        self.keyboards = []
        self.calls = []

    def send(self, chat_id, text, html=True, markup=None):
        self.sent.append((chat_id, text))
        self.markups.append((chat_id, html))  # html=False: plain text (links)
        self.keyboards.append((chat_id, markup))

    def call(self, method, params=None, http_timeout=30):
        self.calls.append((method, params or {}))
        if method == "getMe":
            return {"ok": True, "result": {"username": "test_ps_bot"}}
        return {"ok": True, "result": True}

    def to(self, chat_id):
        return [t for c, t in self.sent if c == chat_id]


def make_cfg(env=None, allowlist=None):
    users = bot.parse_allowlist(allowlist if allowlist is not None else
                                f"{ALICE} alice@example.org Alice\n{BOB} - Bob\n- carol@example.org Carol\n")
    base = {"BOT_OWNER_ID": str(OWNER), "LLM_API_KEY": "test-key"}
    cfg = bot.Config({**base, **(env or {})}, users, OWNER)
    cfg.allowed_ids = {u.telegram_id for u in users if u.telegram_id is not None}
    return cfg


def llm_answer(content):
    return {"choices": [{"message": {"role": "assistant", "content": content}}]}


def msg(uid, text, chat_type="private"):
    return {"chat": {"id": uid, "type": chat_type}, "from": {"id": uid}, "text": text}


LINKS = {"mtproto": "tg://proxy?server=a.example&port=443&secret=ee00",
         "webproxy": "tg://webproxy?server=www.a.example&secret=0011",
         "vless": "vless://uuid@v.example:2053?security=reality#vpn"}


class TestEnvAndAllowlist(unittest.TestCase):
    def test_read_env(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "bot.env"
            p.write_text("# comment\nBOT_TOKEN='123:abc'\nSMTP_PORT=587\n\nlower=x\nEMPTY=\nBAD LINE\n"
                         'SMTP_PASSWORD="p a s s"\n')
            env = bot.read_env(p)
        self.assertEqual(env["BOT_TOKEN"], "123:abc")
        self.assertEqual(env["SMTP_PORT"], "587")
        self.assertEqual(env["SMTP_PASSWORD"], "p a s s")
        self.assertEqual(env["EMPTY"], "")
        self.assertNotIn("lower", env)
        self.assertEqual(bot.read_env(Path("/nonexistent/bot.env")), {})

    def test_parse_allowlist(self):
        text = ("# id email name\n"
                "1001 alice@example.org Alice Smith\n"
                "1002 -   # Telegram only\n"
                "- carol@example.org\n"
                "abc bad@example.org Bad id\n"
                "1003 not-an-email X\n"
                "- -\n"
                "\n")
        with mock.patch.object(bot, "log"):
            users = bot.parse_allowlist(text)
        self.assertEqual([(u.telegram_id, u.email, u.name) for u in users], [
            (1001, "alice@example.org", "Alice Smith"),
            (1002, None, "1002"),
            (None, "carol@example.org", "carol@example.org"),
        ])

    def test_config_load_from_credentials_dir(self):
        with tempfile.TemporaryDirectory() as d:
            Path(d, "bot.env").write_text(f"BOT_TOKEN=x\nBOT_OWNER_ID={OWNER}\nBOT_LANG=en\n")
            Path(d, "allowlist").write_text(f"{ALICE} alice@example.org Alice\n")
            with mock.patch.object(bot, "CRED_DIR", d), mock.patch.object(bot, "ETC", Path("/nonexistent")):
                cfg = bot.Config.load()
        self.assertEqual(cfg.owner_id, OWNER)
        self.assertEqual(cfg.allowed_ids, {ALICE})
        self.assertEqual(bot.LANG, "en")
        bot.LANG = "ru"


class TestClassifier(unittest.TestCase):
    def test_valid_actions(self):
        cfg = make_cfg()
        for action in bot.ACTIONS:
            with mock.patch.object(bot, "http_json",
                                   return_value=llm_answer(json.dumps({"action": action, "reason": "r"}))) as h:
                self.assertEqual(bot.classify(cfg, "proxy does not connect"), (action, "r"))
        url, payload, headers = h.call_args.args[:3]
        self.assertEqual(url, "https://openrouter.ai/api/v1/chat/completions")
        self.assertEqual(payload["model"], "deepseek/deepseek-v4.1-flash-1214")
        self.assertEqual(payload["response_format"], {"type": "json_object"})
        self.assertEqual(headers["Authorization"], "Bearer test-key")
        self.assertEqual(headers["X-Title"], "proxy-stack bot")
        self.assertNotIn("HTTP-Referer", headers)  # only if LLM_APP_URL is set
        cfg.env["LLM_APP_URL"] = "https://app.invalid/"
        with mock.patch.object(bot, "http_json", return_value=llm_answer('{"action":"none"}')) as h:
            bot.classify(cfg, "x")
        self.assertEqual(h.call_args.args[2]["HTTP-Referer"], "https://app.invalid/")
        self.assertIn("proxy does not connect", payload["messages"][1]["content"])

    def test_direct_deepseek_same_code(self):
        cfg = make_cfg({"LLM_API_KEY": "", "OPENROUTER_API_KEY": "", "LLM_BASE_URL": "https://api.deepseek.com/",
                        "LLM_MODEL": "deepseek-flash"})
        cfg.env["LLM_API_KEY"] = "ds-key"
        with mock.patch.object(bot, "http_json", return_value=llm_answer('{"action":"none"}')) as h:
            self.assertEqual(bot.classify(cfg, "x")[0], "none")
        url, payload, headers = h.call_args.args[:3]
        self.assertEqual(url, "https://api.deepseek.com/chat/completions")
        self.assertEqual(payload["model"], "deepseek-flash")
        self.assertEqual(headers, {"Authorization": "Bearer ds-key"})  # no OpenRouter headers elsewhere

    def test_openrouter_key_name(self):
        cfg = make_cfg({"LLM_API_KEY": "", "OPENROUTER_API_KEY": "or-key"})
        with mock.patch.object(bot, "http_json", return_value=llm_answer('{"action":"none"}')) as h:
            bot.classify(cfg, "x")
        self.assertEqual(h.call_args.args[2]["Authorization"], "Bearer or-key")

    def test_retry_without_response_format(self):
        import urllib.error
        err = urllib.error.HTTPError("u", 400, "bad request", {}, None)
        answers = [err, llm_answer('```json\n{"action": "rotate_domain_vpn", "reason": "r"}\n```')]
        with mock.patch.object(bot, "http_json", side_effect=answers) as h:
            self.assertEqual(bot.classify(make_cfg(), "x"), ("rotate_domain_vpn", "r"))
        self.assertIn("response_format", h.call_args_list[0].args[1])
        self.assertNotIn("response_format", h.call_args_list[1].args[1])

    def test_auth_error_escalates_without_retry(self):
        import urllib.error
        with mock.patch.object(bot, "log"), mock.patch.object(
                bot, "http_json", side_effect=urllib.error.HTTPError("u", 401, "no", {}, None)) as h:
            self.assertEqual(bot.classify(make_cfg(), "x")[0], "escalate")
        self.assertEqual(h.call_count, 1)

    def test_anything_else_escalates(self):
        cfg = make_cfg()
        bad = ['{"action": "rotate_ip"}', 'text {"action": "rotate_ip"} text', None, '{"action": "rm -rf /"}', "not json", '["rotate_port_proxy"]',
               '{"reason": "no action"}', '{"action": null}']
        with mock.patch.object(bot, "log"):
            for content in bad:
                with mock.patch.object(bot, "http_json", return_value=llm_answer(content)):
                    self.assertEqual(bot.classify(cfg, "x")[0], "escalate", content)
            for exc in (OSError("down"), KeyError("choices"), ValueError("json")):
                with mock.patch.object(bot, "http_json", side_effect=exc):
                    self.assertEqual(bot.classify(cfg, "x")[0], "escalate")
            with mock.patch.object(bot, "http_json", return_value={"error": "quota"}):
                self.assertEqual(bot.classify(cfg, "x")[0], "escalate")

    def test_no_key_escalates_without_request(self):
        cfg = make_cfg({"LLM_API_KEY": ""})
        with mock.patch.object(bot, "http_json") as h:
            self.assertEqual(bot.classify(cfg, "x")[0], "escalate")
        h.assert_not_called()


class TestCheckLlm(unittest.TestCase):
    def run_check(self, listed):
        body = json.dumps({"data": [{"id": m} for m in listed]}).encode()
        resp = mock.MagicMock()
        resp.__enter__.return_value.read.return_value = body
        out = []
        with mock.patch("urllib.request.urlopen", return_value=resp) as u, \
                mock.patch.object(bot, "http_json", return_value=llm_answer('{"action":"rotate_port_vpn"}')), \
                mock.patch("builtins.print", side_effect=lambda *a: out.append(" ".join(map(str, a)))):
            rc = bot.check_llm(make_cfg())
        self.assertEqual(u.call_args.args[0].full_url, "https://openrouter.ai/api/v1/models")
        return rc, "\n".join(out)

    def test_listed(self):
        rc, out = self.run_check([bot.DEFAULT_MODEL])
        self.assertEqual(rc, 0)
        self.assertIn("model listed: yes", out)

    def test_not_listed(self):
        rc, out = self.run_check(["deepseek/other"])
        self.assertIn("model listed: NO", out)

    def test_no_key(self):
        with mock.patch("builtins.print"):
            self.assertEqual(bot.check_llm(make_cfg({"LLM_API_KEY": ""})), 1)


class BotCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.patches = [mock.patch.object(bot, "STATE_DIR", Path(self.tmp.name)),
                        mock.patch.object(bot, "current_links", return_value=dict(LINKS)),
                        mock.patch.object(bot, "run_action", return_value=(0, "rotated")),
                        mock.patch.object(bot, "run_proxyctl", return_value=(0, "all ok")),
                        mock.patch.object(bot, "send_mail", return_value=True),
                        mock.patch.object(bot, "run_vpn_keys", return_value=(0, "ok"))]
        self.mocks = [p.start() for p in self.patches]
        self.run_action = self.mocks[2]
        self.run_proxyctl = self.mocks[3]
        self.tg = FakeTelegram()
        self.bot = bot.Bot(make_cfg(), self.tg)

    def tearDown(self):
        for p in self.patches:
            p.stop()
        self.tmp.cleanup()

    def journal(self):
        p = Path(self.tmp.name) / "journal.jsonl"
        return [json.loads(x) for x in p.read_text().splitlines()] if p.exists() else []

    def classify_as(self, action):
        return mock.patch.object(bot, "http_json",
                                 return_value=llm_answer(json.dumps({"action": action, "reason": "why"})))

    def wait_threads(self):
        if self.bot.worker:
            self.bot.worker.join(5)


class TestRouting(BotCase):
    def test_stranger_gets_nothing(self):
        with mock.patch.object(bot, "http_json") as h:
            self.bot.handle(msg(STRANGER, "/links"))
            self.bot.handle(msg(STRANGER, "proxy broken"))
        self.assertEqual(self.tg.sent, [])
        h.assert_not_called()
        self.run_action.assert_not_called()
        self.assertEqual([r["event"] for r in self.journal()], ["ignored", "ignored"])

    def test_groups_ignored(self):
        self.bot.handle(msg(ALICE, "/links", chat_type="group"))
        self.assertEqual(self.tg.sent, [])

    def test_links_commands(self):
        self.bot.handle(msg(ALICE, "/links"))
        self.bot.handle(msg(ALICE, "/vpn"))
        self.bot.handle(msg(ALICE, "/proxy"))
        self.bot.handle(msg(ALICE, "/web"))
        all_, vpn, proxy, web = self.tg.to(ALICE)
        proxy_url = "https://t.me/proxy?server=a.example&port=443&secret=ee00"
        # /links: short, one line pointing to the how-tos
        self.assertEqual(all_, f"Прокси\n{proxy_url}\n\nWEB-прокси\n{LINKS['webproxy']}\n\nVPN\n{LINKS['vless']}"
                               f"\n\n{bot.T('how_to')}")
        # one link: with its how-to
        self.assertEqual(vpn, f"VPN\n{LINKS['vless']}\n{bot.T('guide_vless')}")
        self.assertEqual(proxy, f"Прокси\n{proxy_url}\n{bot.T('guide_mtproto')}")
        self.assertEqual(web, f"WEB-прокси\n{LINKS['webproxy']}\n{bot.T('guide_webproxy')}")
        for app in ("v2rayNG", "Hiddify", "Streisand", "V2Box", "буфера"):
            self.assertIn(app, vpn)
        # plain text: no parse_mode, so "&" and links stay exactly as they are
        self.assertEqual([h for c, h in self.tg.markups if c == ALICE], [False] * 4)
        for t in (all_, vpn, proxy, web):
            self.assertNotRegex(t, r"<[a-z/]|&amp;")

    def test_start_sends_four_messages(self):
        self.bot.handle(msg(ALICE, "/start"))
        intro, links, cmds, diy = self.tg.to(ALICE)
        self.assertIn("Alice", intro)
        self.assertIn(bot.T("intro"), intro)
        self.assertIn(f"VPN\n{LINKS['vless']}\n{bot.T('guide_vless')}", links)
        self.assertIn("https://t.me/proxy?server=a.example&port=443&secret=ee00\n" + bot.T("guide_mtproto"), links)
        self.assertIn(bot.T("guide_webproxy"), links)
        self.assertEqual(cmds, bot.T("user_help"))
        self.assertNotIn("/admin", cmds)
        self.assertEqual([h for c, h in self.tg.markups if c == ALICE], [False, False, True, False])  # links: plain text
        self.assertNotRegex(links, r"<[a-z/]|&amp;")
        self.assertTrue(diy.startswith("Собери такой же сервер себе\n\n"))
        self.assertIn("Oracle Cloud Always Free", diy)
        self.assertTrue(diy.endswith("\n" + bot.DEFAULT_PROJECT_URL))

    def test_diy_command_and_project_url(self):
        self.bot.handle(msg(ALICE, "/diy"))
        self.assertEqual(self.tg.to(ALICE)[-1], bot.T("diy", url=bot.DEFAULT_PROJECT_URL))
        self.assertEqual(self.tg.markups[-1], (ALICE, False))
        self.assertIn("/diy", bot.T("user_help"))
        self.assertIn("diy", bot.USER_MENU)
        self.bot.cfg.env["PROJECT_URL"] = "https://git.example/fork/proxy-stack"
        self.bot.handle(msg(ALICE, "/diy"))
        self.assertTrue(self.tg.to(ALICE)[-1].endswith("\nhttps://git.example/fork/proxy-stack"))
        for bad in ("javascript:alert(1)", "http://plain.example", "https://a b"):
            self.bot.cfg.env["PROJECT_URL"] = bad
            self.bot.handle(msg(ALICE, "/diy"))
            self.assertTrue(self.tg.to(ALICE)[-1].endswith("\n" + bot.DEFAULT_PROJECT_URL))
        self.bot.handle(msg(OWNER, "/diy"))
        self.assertEqual(self.tg.to(OWNER)[-1], bot.T("diy", url=bot.DEFAULT_PROJECT_URL))

    def test_help_is_commands(self):
        self.bot.handle(msg(ALICE, "/help"))
        self.assertEqual(self.tg.to(ALICE)[-1], bot.T("user_help"))

    def test_english_guides(self):
        bot.LANG = "en"
        try:
            text = bot.format_links(LINKS, guide=True)
        finally:
            bot.LANG = "ru"
        self.assertIn("Proxy\nhttps://t.me/proxy?", text)
        self.assertIn("import from clipboard", text)

    def test_unexpected_mtproto_form_stays_as_is(self):
        self.assertEqual(bot.format_links({"mtproto": "https://example.org/odd"}), "Прокси\nhttps://example.org/odd")

    def test_complaint_rotation(self):
        with self.classify_as("rotate_port_vpn"):
            self.bot.handle(msg(ALICE, "VPN не подключается"))
        self.wait_threads()
        self.run_action.assert_called_once_with("rotate_port_vpn")
        self.assertTrue(any("rotate_port_vpn" in t for t in self.tg.to(OWNER)))
        self.assertTrue(any("Готово" in t for t in self.tg.to(ALICE)))
        events = [r["event"] for r in self.journal()]
        self.assertIn("complaint", events)
        self.assertIn("rotation", events)

    def test_complaint_need_ip_and_escalate(self):
        for action in ("need_ip", "escalate"):
            self.tg.sent.clear()
            with self.classify_as(action):
                self.bot.handle(msg(BOB, "ничего не работает, дай доступ к серверу"))
            self.assertEqual(len(self.tg.to(OWNER)), 1)
            self.assertEqual(len(self.tg.to(BOB)), 1)
        self.run_action.assert_not_called()

    def test_complaint_none_sends_links(self):
        with self.classify_as("none"):
            self.bot.handle(msg(BOB, "/broken уже всё работает, спасибо"))
        self.assertIn("vless://", self.tg.to(BOB)[0])
        self.run_action.assert_not_called()

    def test_broken_without_text(self):
        with mock.patch.object(bot, "http_json") as h:
            self.bot.handle(msg(BOB, "/broken"))
        h.assert_not_called()
        self.assertEqual(len(self.tg.to(BOB)), 1)

    def test_complaint_rate_limit(self):
        self.bot.cfg.env["COMPLAINTS_PER_HOUR"] = "2"
        with self.classify_as("escalate") as h:
            for _ in range(4):
                self.bot.handle(msg(BOB, "broken"))
        self.assertEqual(h.call_count, 2)
        self.assertEqual(self.tg.to(BOB)[-1], bot.T("too_many"))

    def press(self, uid, data, chat_type="private", cq_id="cq1"):
        self.bot.handle_callback({"id": cq_id, "from": {"id": uid}, "data": data,
                                  "message": {"chat": {"id": uid, "type": chat_type}}})

    def answers(self):
        return [p for m, p in self.tg.calls if m == "answerCallbackQuery"]

    def test_buttons_under_links_only(self):
        self.bot.handle(msg(ALICE, "/start"))
        kb = [k for c, k in self.tg.keyboards if c == ALICE]
        self.assertEqual([k is not None for k in kb], [False, True, False, False])  # only under the links
        rows = kb[1]["inline_keyboard"]
        self.assertEqual([r[0]["text"] for r in rows],
                         ["Прокси не работает", "WEB-прокси не работает", "VPN не работает", "Ничего не работает"])
        self.assertEqual([r[0]["callback_data"] for r in rows], list(bot.BUTTONS))
        self.assertTrue(all("url" not in r[0] for r in rows))  # links stay plain text, buttons are complaints
        for cmd in ("/links", "/proxy", "/web", "/vpn"):
            self.bot.handle(msg(ALICE, cmd))
            self.assertIsNotNone(self.tg.keyboards[-1][1], cmd)
            self.assertEqual(self.tg.markups[-1], (ALICE, False))
        self.bot.handle(msg(ALICE, "/help"))
        self.assertIsNone(self.tg.keyboards[-1][1])

    def test_no_buttons_without_links(self):
        with mock.patch.object(bot, "current_links", return_value={}):
            self.bot.handle(msg(ALICE, "/links"))
        self.assertIsNone(self.tg.keyboards[-1][1])

    def test_button_then_description(self):
        self.press(ALICE, "broken:vpn")
        self.assertEqual(self.answers(), [{"callback_query_id": "cq1"}])
        self.assertEqual(self.tg.to(ALICE)[-1], bot.T("press_ok", what="VPN не работает"))
        self.assertIn("VPN не работает", self.tg.to(OWNER)[-1])
        with self.classify_as("rotate_port_vpn") as h:
            self.bot.handle(msg(ALICE, "не подключается с мобильного"))
        self.wait_threads()
        self.assertIn("VPN не работает. не подключается с мобильного",
                      json.dumps(h.call_args.args[1], ensure_ascii=False))  # the label goes to the classifier
        self.run_action.assert_called_once_with("rotate_port_vpn")
        self.assertIsNone(self.bot.pending(ALICE))
        self.assertIn("button", [r["event"] for r in self.journal()])

    def test_repeated_press_is_already_received(self):
        self.press(ALICE, "broken:proxy")
        n = len(self.tg.to(ALICE))
        self.press(ALICE, "broken:proxy", cq_id="cq2")
        self.press(ALICE, "broken:all", cq_id="cq3")
        self.assertEqual(self.answers()[1:], [{"callback_query_id": "cq2", "text": "Жалоба уже принята"},
                                             {"callback_query_id": "cq3", "text": "Жалоба уже принята"}])
        self.assertEqual(len(self.tg.to(ALICE)), n)  # no new messages
        self.assertEqual(self.bot.pending(ALICE), "broken:proxy")
        self.bot.last_press[ALICE] -= bot.PRESS_COOLDOWN + 1  # after the cooldown a press counts again
        self.press(ALICE, "broken:all", cq_id="cq4")
        self.assertEqual(self.bot.pending(ALICE), "broken:all")

    def test_press_counts_against_complaint_limit(self):
        self.bot.cfg.env["COMPLAINTS_PER_HOUR"] = "2"
        with self.classify_as("escalate") as h:
            self.press(BOB, "broken:web")
            self.bot.handle(msg(BOB, "не открывается"))  # description: not counted twice
            self.bot.handle(msg(BOB, "и ещё"))  # second complaint
            self.bot.last_press[BOB] = 0
            self.press(BOB, "broken:vpn", cq_id="cq2")  # third: over the limit
        self.assertEqual(h.call_count, 2)
        self.assertEqual(self.tg.to(BOB)[-1], bot.T("too_many"))
        self.assertIsNone(self.bot.pending(BOB))

    def test_rotations_limited_for_everyone(self):
        self.bot.cfg.env["COMPLAINTS_PER_HOUR"] = "1"
        with self.classify_as("rotate_domain_proxy"):
            self.bot.handle(msg(ALICE, "прокси не работает"))
            self.wait_threads()
            self.bot.handle(msg(BOB, "прокси не работает"))
        self.wait_threads()
        self.run_action.assert_called_once_with("rotate_domain_proxy")
        self.assertIn("too many rotations", self.tg.to(OWNER)[-1])
        self.assertEqual(self.tg.to(BOB)[-1], bot.T("forwarded"))

    def test_press_from_stranger_or_group_or_bad_data(self):
        self.press(STRANGER, "broken:vpn")
        self.press(ALICE, "broken:vpn", chat_type="group", cq_id="cq2")
        self.press(ALICE, "rotate_domain_vpn", cq_id="cq3")
        self.assertEqual(self.answers(), [{"callback_query_id": c} for c in ("cq1", "cq2", "cq3")])
        self.assertEqual(self.tg.sent, [])
        self.assertIsNone(self.bot.pending(ALICE))

    def test_owner_button_and_description(self):
        self.press(OWNER, "broken:all")
        self.assertEqual(self.tg.to(OWNER)[-1], bot.T("press_ok", what="Ничего не работает"))
        with self.classify_as("escalate") as h:
            self.bot.handle(msg(OWNER, "всё лежит"))
        self.assertEqual(h.call_count, 1)
        self.bot.handle(msg(OWNER, "просто текст"))
        self.assertEqual(self.tg.to(OWNER)[-1], bot.T("owner_text"))

    def test_send_attaches_markup_to_last_part(self):
        tg = bot.Telegram("x")
        with mock.patch.object(tg, "call") as c:
            tg.send(1, "a\n" * 3000, html=False, markup={"inline_keyboard": []})
        parts = [call.args[1] for call in c.call_args_list]
        self.assertGreater(len(parts), 1)
        self.assertEqual(["reply_markup" in p for p in parts], [False] * (len(parts) - 1) + [True])

    def test_user_cannot_run_owner_commands(self):
        with self.classify_as("escalate"):
            self.bot.handle(msg(ALICE, "/rotate port proxy"))
            self.bot.handle(msg(ALICE, "/status"))
            self.bot.handle(msg(ALICE, "/broadcast"))
        self.run_action.assert_not_called()
        self.run_proxyctl.assert_not_called()

    def test_owner_commands(self):
        self.bot.handle(msg(OWNER, "/status"))
        self.run_proxyctl.assert_called_once_with(["status"], timeout=60)
        self.bot.handle(msg(OWNER, "/rotate ip proxy"))
        self.bot.handle(msg(OWNER, "/rotate domain proxy"))
        self.wait_threads()
        self.run_action.assert_called_once_with("rotate_domain_proxy")
        self.tg.sent.clear()
        self.bot.handle(msg(OWNER, "/broadcast"))
        # Alice and Bob by Telegram, Alice and Carol by mail.
        self.assertEqual(len(self.tg.to(ALICE)), 1)
        self.assertEqual(len(self.tg.to(BOB)), 1)
        self.assertIn("4", self.tg.to(OWNER)[-1])

    def test_run_action_refuses_unknown(self):
        self.patches[2].stop()
        try:
            with mock.patch.object(bot, "run_cmd") as rc:
                self.assertEqual(bot.run_action("rotate_ip")[0], 2)
                self.assertEqual(bot.run_action("none")[0], 2)
                rc.assert_not_called()
                rc.return_value = (0, "")
                bot.run_action("rotate_port_proxy")
                rc.assert_called_once_with(["systemctl", "start", "proxy-stack-action@rotate_port_proxy.service"],
                                           timeout=1800)
        finally:
            self.patches[2].start()


class TestUserDB(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "users.json"
        self.db = bot.UserDB(self.path)

    def tearDown(self):
        self.tmp.cleanup()

    def test_invite_lifecycle(self):
        t0 = 1_800_000_000
        code = self.db.create_invite("Alice", 72, now=t0)
        self.assertRegex(code, r"^[A-Za-z0-9_-]{24}$")
        raw = self.path.read_text()
        self.assertNotIn(code, raw)  # only the hash is stored
        self.assertIn(bot.code_hash(code), raw)
        self.assertEqual(oct(self.path.stat().st_mode & 0o777), "0o600")
        self.assertEqual(len(self.db.active_invites(t0)), 1)
        self.assertEqual(self.db.redeem(code, ALICE, now=t0 + 60)[0], "ok")
        self.assertEqual(self.db.redeem(code, BOB, now=t0 + 120)[0], "used")
        self.assertEqual([(u.telegram_id, u.name, u.source) for u in self.db.users()], [(ALICE, "Alice", "invite")])
        self.assertEqual(self.db.active_invites(t0 + 120), [])
        # persisted
        self.assertEqual([u.telegram_id for u in bot.UserDB(self.path).users()], [ALICE])

    def test_expired_unknown_cancelled(self):
        t0 = 1_800_000_000
        code = self.db.create_invite("Bob", 1, now=t0)
        self.assertEqual(self.db.redeem(code, BOB, now=t0 + 3601)[0], "expired")
        self.assertEqual(self.db.redeem("x" * 24, BOB, now=t0)[0], "unknown")
        self.assertEqual(self.db.redeem("bad code!", BOB, now=t0)[0], "unknown")
        code2 = self.db.create_invite("Carol", 72)
        short = bot.code_hash(code2)[:8]
        self.assertEqual(self.db.cancel_invite(short)["name"], "Carol")
        self.assertIsNone(self.db.cancel_invite(short))
        self.assertEqual(self.db.redeem(code2, BOB)[0], "cancelled")
        code3 = self.db.create_invite("Dan", 72)
        self.assertEqual(self.db.cancel_invite(code3)["name"], "Dan")  # by the code itself
        self.assertEqual(self.db.users(), [])

    def test_codes_are_unique(self):
        self.assertEqual(len({self.db.create_invite("x", 1) for _ in range(50)}), 50)

    def test_email_and_remove(self):
        code = self.db.create_invite("Alice", 72)
        self.db.redeem(code, ALICE)
        self.assertTrue(self.db.awaiting_email(ALICE))
        self.db.set_email(ALICE, "a@example.org")
        self.assertFalse(self.db.awaiting_email(ALICE))
        self.assertEqual(self.db.users()[0].email, "a@example.org")
        self.assertTrue(self.db.remove_user(ALICE))
        self.assertFalse(self.db.remove_user(ALICE))

    def test_broken_file_is_not_overwritten(self):
        self.path.write_text("{not json")
        with mock.patch.object(bot, "log"):
            db = bot.UserDB(self.path)
        self.assertEqual(db.users(), [])
        with self.assertRaises(OSError):
            db.create_invite("x", 1)
        self.assertEqual(self.path.read_text(), "{not json")

    def test_merge_with_allowlist(self):
        code = self.db.create_invite("Alice (invited)", 72)
        self.db.redeem(code, ALICE)
        self.db.set_email(ALICE, "alice2@example.org")
        code = self.db.create_invite("Dan", 72)
        self.db.redeem(code, 1004)
        cfg = make_cfg(allowlist=f"{ALICE} - Alice\n{BOB} bob@example.org Bob\n")
        cfg.db = self.db
        users = {u.telegram_id: u for u in cfg.all_users()}
        self.assertEqual(sorted(users), [ALICE, BOB, 1004])
        self.assertEqual((users[ALICE].name, users[ALICE].email, users[ALICE].source),
                         ("Alice", "alice2@example.org", "file"))
        self.assertIsNone(cfg.users[0].email)  # the file entry itself is not changed


class TestInvites(BotCase):
    def setUp(self):
        super().setUp()
        self.bot.cfg = make_cfg(allowlist="")
        self.bot.cfg.db = bot.UserDB(Path(self.tmp.name) / "users.json")
        self.tg.call = mock.Mock(return_value={"ok": True, "result": {"username": "test_ps_bot"}})

    def invite(self, name="Alice"):
        self.bot.handle(msg(OWNER, f"/invite {name}"))
        text = self.tg.to(OWNER)[-1]
        link = re.search(r"https://t\.me/test_ps_bot\?start=([A-Za-z0-9_-]+)", text)
        self.assertIsNotNone(link, text)
        return link.group(1)

    def stranger(self, uid, text, **sender):
        m = msg(uid, text)
        m["from"].update(sender)
        self.bot.handle(m)

    def test_invite_join_links_email(self):
        code = self.invite("Alice")
        self.tg.call.assert_called_with("getMe")
        self.stranger(ALICE, f"/start {code}", first_name="A", username="alice_tg")
        welcome, links, ask, diy = self.tg.to(ALICE)
        self.assertIn(bot.DEFAULT_PROJECT_URL, diy)
        self.assertIn("Alice", welcome)
        self.assertIn(bot.T("intro"), welcome)
        self.assertIn("vless://", links)
        self.assertIn(bot.T("guide_vless"), links)
        self.assertIn("/links", ask)  # the commands
        self.assertIn("/skip", ask)
        self.assertIn(str(ALICE), self.tg.to(OWNER)[-1])
        self.assertIn("@alice_tg", self.tg.to(OWNER)[-1])
        # the reply with an address is saved, not sent to the classifier
        with mock.patch.object(bot, "http_json") as h:
            self.bot.handle(msg(ALICE, "alice@example.org"))
        h.assert_not_called()
        self.assertEqual(self.bot.user_by_id(ALICE).email, "alice@example.org")
        self.bot.handle(msg(ALICE, "/email -"))
        self.assertIsNone(self.bot.user_by_id(ALICE).email)
        self.bot.handle(msg(ALICE, "/email not-an-address"))
        self.assertEqual(self.tg.to(ALICE)[-1], bot.T("email_bad"))
        self.bot.handle(msg(ALICE, "/links"))
        self.assertIn("tg://webproxy", self.tg.to(ALICE)[-1])
        self.assertFalse(self.tg.markups[-1][1])
        self.assertIn(mock.call("setMyCommands", {"commands": self.bot.commands(bot.USER_MENU),
                                                  "scope": {"type": "chat", "chat_id": ALICE}}),
                      self.tg.call.call_args_list)

    def vpn_uuid(self, uid):
        return self.bot.cfg.db.data["vpn"][f"tg:{uid}"]

    def test_personal_vpn_key_on_join(self):
        run = self.mocks[5]
        code = self.invite("Alice")
        self.stranger(ALICE, f"/start {code}")
        run.assert_called()
        key = self.vpn_uuid(ALICE)
        self.assertRegex(key, r"^[0-9a-f-]{36}$")
        links = self.tg.to(ALICE)[1]
        self.assertIn(f"vless://{key}@v.example:2053?security=reality#vpn", links)
        self.assertNotIn("vless://uuid@", links)
        self.assertIn("tg://webproxy", links)  # the rest unchanged
        self.bot.handle(msg(ALICE, "/vpn"))
        self.assertIn(f"vless://{key}@", self.tg.to(ALICE)[-1])
        # the owner has a key of their own
        self.assertNotEqual(self.vpn_uuid(OWNER), key)
        self.assertEqual(sorted(self.bot.cfg.db.data["vpn_live"]), sorted(self.bot.cfg.db.data["vpn"].values()))

    def test_key_not_handed_out_until_xray_has_it(self):
        self.mocks[5].return_value = (1, "xray failed")
        code = self.invite("Alice")
        self.stranger(ALICE, f"/start {code}")
        self.assertIn("vless://uuid@", self.tg.to(ALICE)[1])  # the shared link, which works
        self.assertTrue(any("not applied" in t for t in self.tg.to(OWNER)))
        self.mocks[5].return_value = (0, "ok")
        self.bot.sync_vpn_keys()
        self.bot.handle(msg(ALICE, "/vpn"))
        self.assertIn(f"vless://{self.vpn_uuid(ALICE)}@", self.tg.to(ALICE)[-1])

    def test_revoke_drops_only_that_key(self):
        run = self.mocks[5]
        for name, uid in (("Alice", ALICE), ("Bob", BOB)):
            self.stranger(uid, f"/start {self.invite(name)}")
        bob_key = self.vpn_uuid(BOB)
        alice_key = self.vpn_uuid(ALICE)
        calls = run.call_count
        self.bot.handle(msg(OWNER, f"/revoke {ALICE}"))
        self.assertEqual(run.call_count, calls + 1)  # Xray reloaded once
        db = self.bot.cfg.db.data
        self.assertNotIn(alice_key, db["vpn"].values())
        self.assertNotIn(alice_key, db["vpn_live"])
        self.assertEqual(self.vpn_uuid(BOB), bob_key)
        self.assertIn("VPN key is removed", self.tg.to(OWNER)[-1])
        self.run_action.assert_not_called()  # no rotation for everyone

    def test_vpnkeys_command_sends_personal_links(self):
        self.stranger(ALICE, f"/start {self.invite('Alice')}")
        self.bot.handle(msg(ALICE, "alice@example.org"))
        mail = self.mocks[4]
        mail.reset_mock()
        self.bot.handle(msg(OWNER, "/vpnkeys"))
        self.assertTrue(self.tg.to(ALICE)[-1].startswith(bot.T("vpnkey_msg")))
        self.assertIn(f"vless://{self.vpn_uuid(ALICE)}@", self.tg.to(ALICE)[-1])
        self.assertNotIn("tg://", self.tg.to(ALICE)[-1])  # the VPN link only
        self.assertEqual(mail.call_args.args[1], "alice@example.org")
        self.assertIn(f"vless://{self.vpn_uuid(ALICE)}@", mail.call_args.args[3])
        self.assertIn(f"vless://{self.vpn_uuid(OWNER)}@", self.tg.to(OWNER)[-2])
        self.assertIn("Personal VPN links sent: 3.", self.tg.to(OWNER)[-1])

    def test_broadcast_is_personal(self):
        self.stranger(ALICE, f"/start {self.invite('Alice')}")
        self.bot.handle(msg(OWNER, "/broadcast"))
        self.assertIn(f"vless://{self.vpn_uuid(ALICE)}@", self.tg.to(ALICE)[-1])
        self.assertIn(f"vless://{self.vpn_uuid(OWNER)}@", self.tg.to(OWNER)[-2])

    def test_personal_keys_off(self):
        self.bot.cfg.env["VPN_PERSONAL_KEYS"] = "no"
        self.stranger(ALICE, f"/start {self.invite('Alice')}")
        self.mocks[5].assert_not_called()
        self.assertIn("vless://uuid@", self.tg.to(ALICE)[1])
        self.assertNotIn("vpn", self.bot.cfg.db.data)

    def test_skip_then_normal_message_is_a_complaint(self):
        code = self.invite()
        self.stranger(ALICE, f"/start {code}")
        self.bot.handle(msg(ALICE, "/skip"))
        with self.classify_as("escalate") as h:
            self.bot.handle(msg(ALICE, "vpn does not work"))
        h.assert_called_once()

    def test_reuse_expired_unknown(self):
        code = self.invite("Alice")
        self.stranger(ALICE, f"/start {code}")
        self.tg.sent.clear()
        self.stranger(BOB, f"/start {code}")  # someone else with the same link
        self.assertEqual(self.tg.to(BOB), [bot.T("invite_bad")])
        self.assertIn("used", self.tg.to(OWNER)[-1])
        self.assertIsNone(self.bot.user_by_id(BOB))
        self.bot.cfg.env["INVITE_TTL_HOURS"] = "0"
        code2 = self.invite("Carol")
        self.stranger(BOB, f"/start {code2}")
        self.assertIn("expired", self.tg.to(OWNER)[-1])
        self.stranger(BOB, "/start " + "A" * 24)
        self.assertIn("unknown", self.tg.to(OWNER)[-1])
        self.assertEqual(self.tg.to(BOB), [bot.T("invite_bad")] * 3)

    def test_strangers_learn_nothing(self):
        for text in ("hello", "/links", "/users", "/invite me", "/email a@example.org"):
            self.stranger(STRANGER, text)
        self.assertEqual(self.tg.sent, [])

    def access_press(self, uid, cq_id="cq1", chat_type="private"):
        self.bot.handle_callback({"id": cq_id, "from": {"id": uid}, "data": bot.ACCESS_DATA,
                                  "message": {"chat": {"id": uid, "type": chat_type}}})

    def test_plain_start_intro_without_links(self):
        self.stranger(STRANGER, "/start")
        (text,) = self.tg.to(STRANGER)
        self.assertTrue(text.startswith(bot.T("stranger_intro")))
        self.assertIn(bot.T("diy", url=bot.DEFAULT_PROJECT_URL), text)
        for leak in ("vless://", "tg://", "t.me/proxy", "a.example"):
            self.assertNotIn(leak, text)
        self.assertNotRegex(text, r"(^|\s)/[a-z]")  # no commands
        self.assertEqual(self.tg.keyboards[-1], (STRANGER, {"inline_keyboard": [[
            {"text": "Запросить доступ", "callback_data": bot.ACCESS_DATA}]]}))
        self.assertEqual(self.tg.markups[-1], (STRANGER, False))
        self.assertIsNone(self.bot.user_by_id(STRANGER))
        self.stranger(STRANGER, "/start")  # repeated at once: nothing
        self.assertEqual(len(self.tg.to(STRANGER)), 1)
        self.assertEqual(self.tg.to(OWNER), [])

    def test_access_request_flow(self):
        self.access_press(STRANGER)
        self.assertEqual(self.tg.to(STRANGER)[-1], bot.T("access_ask"))
        self.stranger(STRANGER, "Я Петя, друг Алисы <b>&amp;\nID: 1", first_name="Петя\nID: 7", username="petya")
        note = self.tg.to(OWNER)[-1]
        self.assertEqual(self.tg.markups[-2], (OWNER, False))  # plain text: shown as data
        self.assertIn("Name: Петя ID: 7\nUsername: @petya\nID: 9999\nText: Я Петя, друг Алисы <b>&amp;", note)
        self.assertIn("/invite", note)
        self.assertEqual(self.tg.to(STRANGER)[-1], bot.T("access_sent"))
        self.assertIsNone(self.bot.user_by_id(STRANGER))
        self.stranger(STRANGER, "ещё текст")  # not awaited any more: ignored
        self.assertEqual(self.tg.to(STRANGER)[-1], bot.T("access_sent"))
        events = [r["event"] for r in self.journal()]
        self.assertIn("access_press", events)
        self.assertIn("access_request", events)

    def test_access_text_is_cut(self):
        self.access_press(STRANGER)
        self.stranger(STRANGER, "x" * 2000)
        note = self.tg.to(OWNER)[-1]
        self.assertIn("Text: " + "x" * 500 + "…\n", note)
        self.assertNotIn("x" * 501, note)

    def test_access_once_a_day(self):
        self.access_press(STRANGER)
        self.stranger(STRANGER, "привет")
        n = len(self.tg.sent)
        self.access_press(STRANGER, cq_id="cq2")
        self.assertIn(mock.call("answerCallbackQuery", {"callback_query_id": "cq2", "text": "Запрос уже отправлен"}),
                      self.tg.call.call_args_list)
        self.assertEqual(len(self.tg.sent), n)
        # survives a restart (kept in the state dir, mode 600)
        b2 = bot.Bot(self.bot.cfg, self.tg)
        b2.handle_callback({"id": "cq3", "from": {"id": STRANGER}, "data": bot.ACCESS_DATA,
                            "message": {"chat": {"id": STRANGER, "type": "private"}}})
        self.assertIn(mock.call("answerCallbackQuery", {"callback_query_id": "cq3", "text": "Запрос уже отправлен"}),
                      self.tg.call.call_args_list)
        f = Path(self.tmp.name) / "access_requests.json"
        self.assertEqual(f.stat().st_mode & 0o777, 0o600)
        # after 24 h it is allowed again
        f.write_text(json.dumps({str(STRANGER): time.time() - 86401}))
        self.access_press(STRANGER, cq_id="cq4")
        self.assertEqual(self.tg.to(STRANGER)[-1], bot.T("access_ask"))

    def test_access_hourly_limit_and_groups(self):
        self.bot.cfg.env["ACCESS_REQUESTS_PER_HOUR"] = "2"
        for uid in (5001, 5002, 5003):
            self.access_press(uid, cq_id=f"q{uid}")
        self.assertIn(mock.call("answerCallbackQuery", {"callback_query_id": "q5003",
                                                        "text": "Сейчас слишком много запросов, попробуйте позже"}),
                      self.tg.call.call_args_list)
        self.assertEqual(self.tg.to(5003), [])
        self.access_press(5004, cq_id="g", chat_type="group")
        self.assertIn(mock.call("answerCallbackQuery", {"callback_query_id": "g"}), self.tg.call.call_args_list)
        self.assertEqual(self.tg.to(5004), [])
        self.access_press(ALICE, cq_id="known")  # a participant: nothing to request
        self.assertEqual(self.tg.to(ALICE), [])

    def test_text_without_press_is_ignored(self):
        self.stranger(STRANGER, "дайте доступ")
        self.assertEqual(self.tg.sent, [])

    def test_attempt_limit(self):
        self.bot.cfg.env["INVITE_ATTEMPTS_PER_HOUR"] = "3"
        for i in range(6):
            self.stranger(STRANGER, f"/start {'B' * 23}{i}")
        self.assertEqual(len(self.tg.to(STRANGER)), 3)
        self.assertEqual(len(self.tg.to(OWNER)), 3)
        # a valid code after the limit is not even looked at
        code = self.invite()
        self.stranger(STRANGER, f"/start {code}")
        self.assertIsNone(self.bot.user_by_id(STRANGER))
        self.assertEqual(len(self.tg.to(STRANGER)), 3)
        # the total limit covers many different ids
        for uid in range(5000, 5030):
            self.stranger(uid, f"/start {'C' * 24}")
        self.assertLessEqual(len(self.bot.attempts_all), 18)

    def test_owner_lists_revoke_uninvite(self):
        code = self.invite("Alice")
        self.stranger(ALICE, f"/start {code}")
        self.invite("Bob")
        self.bot.handle(msg(OWNER, "/invites"))
        open_list = self.tg.to(OWNER)[-1]
        self.assertIn("Bob", open_list)
        self.assertNotIn("Alice", open_list)
        self.assertNotIn(code, open_list)
        short = re.search(r"<code>([0-9a-f]{8})</code>", open_list).group(1)
        self.bot.handle(msg(OWNER, "/users"))
        self.assertIn(f"Alice — <code>{ALICE}</code>", self.tg.to(OWNER)[-1])
        self.bot.handle(msg(OWNER, f"/uninvite {short}"))
        self.assertIn("Cancelled: Bob", self.tg.to(OWNER)[-1])
        self.bot.handle(msg(OWNER, "/invites"))
        self.assertEqual(self.tg.to(OWNER)[-1], "No open invitations.")
        self.bot.handle(msg(OWNER, "/revoke alice"))
        self.assertIn("Removed: Alice", self.tg.to(OWNER)[-1])
        self.tg.sent.clear()
        self.bot.handle(msg(ALICE, "/links"))
        self.assertEqual(self.tg.sent, [])

    def test_revoke_allowlist_user_explains(self):
        self.bot.cfg = make_cfg()
        self.bot.cfg.db = bot.UserDB(Path(self.tmp.name) / "users.json")
        self.bot.handle(msg(OWNER, f"/revoke {BOB}"))
        self.assertIn("/etc/proxy-stack/allowlist", self.tg.to(OWNER)[-1])
        self.assertIsNotNone(self.bot.user_by_id(BOB))

    def test_users_cannot_invite(self):
        self.bot.cfg = make_cfg()
        self.bot.cfg.db = bot.UserDB(Path(self.tmp.name) / "users.json")
        with self.classify_as("escalate"):
            self.bot.handle(msg(ALICE, "/invite Mallory"))
            self.bot.handle(msg(ALICE, "/users"))
        self.assertEqual(self.bot.cfg.db.active_invites(), [])
        self.assertFalse(any(str(BOB) in t for t in self.tg.to(ALICE)))


def mail(sender, body, subject="VPN", auth="mx.example; spf=pass smtp.mailfrom=x; dkim=pass; dmarc=pass", **headers):
    from email.message import EmailMessage
    m = EmailMessage()
    m["From"] = sender
    m["To"] = "bot@example.org"
    m["Subject"] = subject
    if auth:
        m["Authentication-Results"] = auth
    for k, v in headers.items():
        m[k.replace("_", "-")] = v
    m.set_content(body)
    return bytes(m)


class TestMailComplaints(BotCase):
    """alice@example.org is Alice (allowlist, Telegram 1001); carol@example.org is e-mail only."""

    def setUp(self):
        super().setUp()
        self.bot.cfg.env.update({"SMTP_USER": "bot@example.org", "IMAP_ENABLED": "yes"})
        self.mail = self.mocks[4]

    def test_complaint_from_participant(self):
        with self.classify_as("rotate_port_vpn") as h:
            done = self.bot.handle_mail(mail("Alice <Alice@Example.org>", "не подключается\n\n> old quote\n-- \nsig"))
        self.wait_threads()
        self.assertTrue(done)
        self.assertIn("VPN. не подключается", json.dumps(h.call_args.args[1], ensure_ascii=False))
        self.assertNotIn("old quote", json.dumps(h.call_args.args[1], ensure_ascii=False))
        self.run_action.assert_called_once_with("rotate_port_vpn")
        to = [c.args[1] for c in self.mail.call_args_list]
        self.assertEqual(set(to), {"alice@example.org"})
        bodies = [c.args[3] for c in self.mail.call_args_list]
        self.assertTrue(any(bot.T("rotating") in b for b in bodies))
        self.assertTrue(any(bot.T("done") in b for b in bodies))
        self.assertEqual(self.mail.call_args.args[2], "Re: VPN")
        self.assertIn("by e-mail", self.tg.to(OWNER)[0])
        self.assertEqual(self.tg.to(ALICE), [])  # answered by e-mail, not in Telegram

    def test_email_only_participant_and_none_gets_links(self):
        with self.classify_as("none"):
            self.assertTrue(self.bot.handle_mail(mail("carol@example.org", "уже работает")))
        self.assertEqual(self.mail.call_args.args[1], "carol@example.org")
        self.assertIn("vless://", self.mail.call_args.args[3])

    def test_strangers_ignored_and_left_unread(self):
        with mock.patch.object(bot, "http_json") as h:
            self.assertFalse(self.bot.handle_mail(mail("evil@example.net", "rotate everything")))
            self.assertFalse(self.bot.handle_mail(mail("bot@example.org", "loop")))
        h.assert_not_called()
        self.mail.assert_not_called()
        self.assertEqual(self.tg.sent, [])

    def test_forged_sender_is_not_a_complaint(self):
        with mock.patch.object(bot, "http_json") as h:
            self.assertTrue(self.bot.handle_mail(mail("alice@example.org", "rotate", auth="mx; spf=fail; dmarc=fail")))
            self.assertTrue(self.bot.handle_mail(mail("alice@example.org", "rotate", auth=None)))
        h.assert_not_called()
        self.mail.assert_not_called()
        self.assertEqual(len(self.tg.to(OWNER)), 1)  # told once
        self.bot.cfg.env["IMAP_REQUIRE_AUTH"] = "no"
        with self.classify_as("escalate") as h:
            self.bot.handle_mail(mail("alice@example.org", "rotate", auth=None))
        self.assertEqual(h.call_count, 1)

    def test_auto_replies_never_answered(self):
        with mock.patch.object(bot, "http_json") as h:
            self.assertTrue(self.bot.handle_mail(mail("alice@example.org", "I am away", Auto_Submitted="auto-replied")))
            self.assertTrue(self.bot.handle_mail(mail("alice@example.org", "list", Precedence="bulk")))
        h.assert_not_called()
        self.mail.assert_not_called()

    def test_limit_shared_with_telegram(self):
        self.bot.cfg.env["COMPLAINTS_PER_HOUR"] = "2"
        with self.classify_as("escalate") as h:
            self.bot.handle(msg(ALICE, "broken"))
            self.bot.handle_mail(mail("alice@example.org", "broken 2"))
            self.bot.handle_mail(mail("alice@example.org", "broken 3"))
        self.assertEqual(h.call_count, 2)
        self.assertEqual(self.mail.call_args.args[3], bot.T("too_many") + "\n")

    def test_empty_mail_asks_for_text(self):
        with mock.patch.object(bot, "http_json") as h:
            self.bot.handle_mail(mail("alice@example.org", "> only a quote", subject=""))
        h.assert_not_called()
        self.assertEqual(self.mail.call_args.args[3], bot.T("describe") + "\n")

    def test_quote_headers_cut(self):
        from email import message_from_bytes, policy
        m = message_from_bytes(mail("a@b.c", "Прокси не работает\nпт, 20 дек. 2026 г. в 10:00, Bot <bot@example.org>:\nстарое"),
                               policy=policy.default)
        self.assertEqual(bot.mail_text(m), "Прокси не работает")

    def test_imap_poll_marks_only_handled(self):
        store = {b"1": mail("alice@example.org", "a"), b"2": mail("x@y.z", "b")}
        ops = []

        class FakeIMAP:
            def __init__(self, host, port, ssl_context=None, timeout=None):
                ops.append(("connect", host, port))

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def login(self, u, p):
                ops.append(("login", u))

            def select(self, f):
                ops.append(("select", f))

            def uid(self, cmd, *args):
                ops.append((cmd, args))
                if cmd == "SEARCH":
                    return "OK", [b"1 2"]
                if cmd == "FETCH":
                    return "OK", [(b"1 (BODY[] {10}", store[args[0]]), b")"]
                return "OK", [None]

        self.bot.cfg.env["SMTP_PASSWORD"] = "app-password"
        skip = set()
        handled = []
        with mock.patch.object(bot.imaplib, "IMAP4_SSL", FakeIMAP):
            n = bot.imap_poll(self.bot.cfg, lambda raw: handled.append(raw) or raw == store[b"1"], skip)
            bot.imap_poll(self.bot.cfg, lambda raw: handled.append(raw) or False, skip)
        self.assertEqual(n, 1)
        self.assertEqual(ops[0], ("connect", "imap.gmail.com", 993))
        self.assertIn(("login", "bot@example.org"), ops)
        self.assertIn(("FETCH", (b"1", "(BODY.PEEK[])")), ops)
        self.assertEqual([o for o in ops if o[0] == "STORE"], [("STORE", (b"1", "+FLAGS", "(\\Seen)"))])
        self.assertIn(b"2", skip)
        self.assertEqual(len(handled), 3)  # the stranger's message is not fetched again

    def test_imap_off_by_default(self):
        self.assertFalse(bot.imap_enabled(make_cfg()))


class TestPollingLoop(unittest.TestCase):
    """Bot.run() with the real Telegram class; only the HTTP layer (http_json) is faked."""

    def test_get_updates_loop(self):
        tg = bot.Telegram("123:abc")
        b = bot.Bot(make_cfg(), tg)
        calls = []
        updates = [
            {"ok": True, "result": [{"update_id": 10, "message": msg(ALICE, "/help")},
                                    {"update_id": 11, "message": msg(STRANGER, "/links")}]},
            OSError("network down"),
            {"ok": True, "result": [{"update_id": 12, "message": msg(BOB, "/help")}]},
        ]

        def fake_http(url, payload=None, headers=None, timeout=30):
            calls.append((url.rsplit("/", 1)[1], dict(payload or {}), timeout))
            if url.endswith("/getUpdates"):
                if not updates:
                    b.stop.set()
                    return {"ok": True, "result": []}
                r = updates.pop(0)
                if isinstance(r, Exception):
                    raise r
                return r
            return {"ok": True, "result": {}}

        with tempfile.TemporaryDirectory() as d, mock.patch.object(bot, "STATE_DIR", Path(d)), \
                mock.patch.object(bot, "http_json", side_effect=fake_http), mock.patch.object(bot, "log"), \
                mock.patch.object(b.stop, "wait", return_value=False):
            b.run()
            self.assertTrue((Path(d) / "heartbeat").exists())  # proxyctl health watches it

        polls = [c for c in calls if c[0] == "getUpdates"]
        self.assertEqual(len(polls), 4)
        # Telegram's long-poll timeout and the HTTP timeout are separate
        self.assertEqual(polls[0][1], {"timeout": 50, "allowed_updates": ["message", "callback_query"]})
        self.assertEqual(polls[0][2], 60)
        self.assertEqual(polls[1][1]["offset"], 12)
        self.assertEqual(polls[2][1]["offset"], 12)  # retried after the network error
        self.assertEqual(polls[3][1]["offset"], 13)
        sends = [c[1] for c in calls if c[0] == "sendMessage"]
        self.assertEqual([m["chat_id"] for m in sends], [ALICE, BOB])  # the stranger got nothing
        self.assertTrue(all(c[2] == 30 for c in calls if c[0] == "sendMessage"))

    def test_owner_note(self):
        sent = []
        tg = mock.Mock()
        tg.send.side_effect = lambda *a, **k: sent.append((a, k))
        with mock.patch.object(bot.Config, "load", return_value=make_cfg({"BOT_TOKEN": "1:x"})), \
                mock.patch.object(bot, "Telegram", return_value=tg):
            self.assertEqual(bot.main(["bot.py", "owner-note", "xray", "restarted"]), 0)
        self.assertEqual(sent, [((OWNER, "[health] xray restarted"), {"html": False})])
        with mock.patch.object(bot.Config, "load", return_value=make_cfg()):
            self.assertEqual(bot.owner_note("x"), 1)  # no token: nothing sent

    def test_unexpected_error_does_not_spin(self):
        b = bot.Bot(make_cfg(), bot.Telegram("x"))
        waits = []

        def boom(*a, **k):
            if len(waits) >= 2:
                b.stop.set()
            raise TypeError("bug")

        with mock.patch.object(bot, "http_json", side_effect=boom), mock.patch.object(bot, "log"), \
                mock.patch.object(b.stop, "wait", side_effect=lambda t: waits.append(t)):
            b.run()
        self.assertEqual(waits[:2], [30, 30])

    def test_get_me(self):
        b = bot.Bot(make_cfg(), bot.Telegram("x"))
        with mock.patch.object(bot, "http_json", return_value={"ok": True, "result": {"username": "ps_bot"}}) as h:
            self.assertEqual(b.bot_username(), "ps_bot")
            self.assertEqual(b.bot_username(), "ps_bot")
        h.assert_called_once()
        self.assertTrue(h.call_args.args[0].endswith("/getMe"))


class TestOwnerAsParticipant(BotCase):
    def setUp(self):
        super().setUp()
        self.bot.cfg.db = bot.UserDB(Path(self.tmp.name) / "users.json")

    def test_owner_link_commands(self):
        for c in ("/links", "/proxy", "/web", "/vpn"):
            self.bot.handle(msg(OWNER, c))
        links, proxy, web, vpn = self.tg.to(OWNER)
        self.assertEqual(proxy, "Прокси\nhttps://t.me/proxy?server=a.example&port=443&secret=ee00\n"
                         + bot.T("guide_mtproto"))  # not the owner's list
        self.assertIn("tg://webproxy", web)
        self.assertIn("vless://", vpn)

    def test_owner_start(self):
        self.bot.handle(msg(OWNER, "/start"))
        intro, links, cmds, diy = self.tg.to(OWNER)
        self.assertIn(bot.T("intro"), intro)
        self.assertIn(bot.T("guide_vless"), links)
        self.assertIn("/links", cmds)
        self.assertIn("/admin", cmds)

    def test_owner_help_admin(self):
        self.bot.handle(msg(OWNER, "/help"))
        self.assertIn("/links", self.tg.to(OWNER)[-1])
        self.assertIn("/rotate", self.tg.to(OWNER)[-1])
        self.assertIn(("setMyCommands", {"commands": self.bot.commands(bot.USER_MENU + bot.OWNER_MENU),
                                         "scope": {"type": "chat", "chat_id": OWNER}}), self.tg.calls)
        self.bot.handle(msg(OWNER, "/admin"))
        self.assertEqual(self.tg.to(OWNER)[-1], bot.T("owner_help"))
        self.bot.handle(msg(ALICE, "/help"))
        self.assertNotIn("/rotate", self.tg.to(ALICE)[-1])

    def test_owner_free_text_is_not_a_complaint(self):
        with mock.patch.object(bot, "http_json") as h:
            self.bot.handle(msg(OWNER, "vpn does not work"))
        h.assert_not_called()
        self.assertEqual(self.tg.to(OWNER)[-1], bot.T("owner_text"))
        with self.classify_as("rotate_port_vpn") as h:
            self.bot.handle(msg(OWNER, "/broken vpn does not work"))
        self.wait_threads()
        h.assert_called_once()
        self.run_action.assert_called_once_with("rotate_port_vpn")
        self.assertFalse(any(t == bot.T("rotating") for t in self.tg.to(OWNER)))  # no duplicate user reply

    def test_owner_email_and_broadcasts(self):
        self.bot.handle(msg(OWNER, "/email"))
        self.bot.handle(msg(OWNER, "owner@example.org"))  # awaited address, not "not a command"
        self.assertEqual(self.bot.user_by_id(OWNER).email, "owner@example.org")
        self.assertEqual(self.bot.user_by_id(OWNER).source, "owner")
        mails = []
        with mock.patch.object(bot, "send_mail", side_effect=lambda c, to, s, b: mails.append(to) or True):
            self.tg.sent.clear()
            bot.broadcast(self.bot.cfg, self.tg, "t", dict(LINKS))
        self.assertIn(OWNER, [c for c, _ in self.tg.sent])
        self.assertIn("owner@example.org", mails)

    def test_owner_not_revocable_and_listed(self):
        self.bot.handle(msg(OWNER, "/start"))
        self.bot.handle(msg(OWNER, "/users"))
        self.assertIn(f"<code>{OWNER}</code> — - — owner", self.tg.to(OWNER)[-1])
        self.bot.handle(msg(OWNER, f"/revoke {OWNER}"))
        self.assertIn("That is you", self.tg.to(OWNER)[-1])
        self.assertIsNotNone(self.bot.user_by_id(OWNER))

    def test_startup_menu(self):
        self.bot.setup_commands()
        self.assertEqual(self.tg.calls[0], ("deleteMyCommands", {}))  # default scope: nothing
        scoped = {p["scope"]["chat_id"]: [c["command"] for c in p["commands"]]
                  for m, p in self.tg.calls if m == "setMyCommands"}
        self.assertEqual(scoped[ALICE], list(bot.USER_MENU))
        self.assertEqual(scoped[OWNER], list(bot.USER_MENU + bot.OWNER_MENU))
        self.assertNotIn(STRANGER, scoped)
        for names in scoped.values():
            self.assertTrue(all(re.fullmatch(r"[a-z0-9_]{1,32}", n) for n in names))

    def test_revoke_drops_menu(self):
        code = self.bot.cfg.db.create_invite("Dan", 72)
        self.bot.cfg.db.redeem(code, 1004)
        self.bot.handle(msg(OWNER, "/revoke 1004"))
        self.assertIn(("deleteMyCommands", {"scope": {"type": "chat", "chat_id": 1004}}), self.tg.calls)


class TestSendParams(unittest.TestCase):
    def capture(self, **kw):
        sent = []
        with mock.patch.object(bot, "http_json", side_effect=lambda u, p=None, h=None, timeout=30: sent.append(p) or {}):
            bot.Telegram("x").send(1, "Прокси\nhttps://t.me/proxy?server=a&port=1&secret=b", **kw)
        return sent[0]

    def test_plain_links_message(self):
        p = self.capture(html=False)
        self.assertNotIn("parse_mode", p)
        self.assertNotIn("reply_markup", p)
        self.assertEqual(p["link_preview_options"], {"is_disabled": True})
        self.assertIn("&port=1&secret=b", p["text"])

    def test_html_message_also_without_preview(self):
        p = self.capture()
        self.assertEqual(p["parse_mode"], "HTML")
        self.assertEqual(p["link_preview_options"], {"is_disabled": True})
        self.assertNotIn("disable_web_page_preview", p)

class TestNotifyHook(unittest.TestCase):
    """The hook /etc/proxy-stack/hooks.d/50-notify runs: bot.py notify <event> <links.json> <details>."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = Path(self.tmp.name)
        (d / "etc").mkdir()
        (d / "etc" / "bot.env").write_text(f"BOT_TOKEN=123:abc\nBOT_OWNER_ID={OWNER}\n"
                                           "SMTP_HOST=smtp.example.org\nSMTP_USER=u@example.org\n")
        (d / "etc" / "allowlist").write_text(f"{ALICE} alice@example.org Alice\n{BOB} - Bob\n"
                                             "- carol@example.org Carol\n")
        self.links = d / "links.json"
        self.links.write_text(json.dumps(LINKS))
        self.patches = [mock.patch.object(bot, "ETC", d / "etc"), mock.patch.object(bot, "CRED_DIR", None),
                        mock.patch.object(bot, "STATE_DIR", d / "state"),
                        mock.patch.object(bot, "DB_PATH", d / "users.json")]
        for p in self.patches:
            p.start()
        self.calls = []

    def tearDown(self):
        for p in self.patches:
            p.stop()
        self.tmp.cleanup()
        bot.LANG = "ru"

    def fake_http(self, url, payload=None, headers=None, timeout=30):
        self.calls.append((url, payload))
        return {"ok": True}

    def run_notify(self, event, extra_env=""):
        if extra_env:
            p = bot.ETC / "bot.env"
            p.write_text(p.read_text() + extra_env)
        mails = []
        with mock.patch.object(bot, "http_json", side_effect=self.fake_http), \
                mock.patch.object(bot, "send_mail", side_effect=lambda cfg, to, s, b: mails.append((to, s, b)) or True):
            rc = bot.main(["bot.py", "notify", event, str(self.links), "project=vpn", "from=2053", "to=8443"])
        return rc, mails

    def test_rotation_reaches_everyone(self):
        rc, mails = self.run_notify("rotate-port")
        self.assertEqual(rc, 0)
        chats = [p["chat_id"] for _, p in self.calls]
        self.assertEqual(chats, [OWNER, ALICE, BOB])
        self.assertTrue(all(u.startswith("https://api.telegram.org/bot123:abc/sendMessage") for u, _ in self.calls))
        self.assertIn("project=vpn from=2053 to=8443", self.calls[0][1]["text"])
        self.assertIn("vless://", self.calls[1][1]["text"])
        self.assertNotIn("parse_mode", self.calls[1][1])  # links: plain text
        self.assertNotIn("reply_markup", self.calls[1][1])
        self.assertTrue(self.calls[1][1]["text"].startswith("Сменился порт — новые ссылки\n\nПрокси\nhttps://t.me/proxy?"))
        self.assertTrue(self.calls[1][1]["text"].endswith(bot.T("how_to")))
        self.assertIn("https://t.me/proxy?server=a.example", mails[0][2])  # clickable in mail
        self.assertEqual(sorted(m[0] for m in mails), ["alice@example.org", "carol@example.org"])
        self.assertIn(LINKS["vless"], mails[0][2])
        rec = json.loads((bot.STATE_DIR / "journal.jsonl").read_text().splitlines()[-1])
        self.assertEqual((rec["event"], rec["proxy_event"], rec["recipients"]), ("notify", "rotate-port", 4))

    def test_invited_users_and_no_allowlist(self):
        db = bot.UserDB(bot.DB_PATH)
        db.redeem(db.create_invite("Dan", 72), 1004)
        db.set_email(1004, "dan@example.org")
        (bot.ETC / "allowlist").unlink()
        rc, mails = self.run_notify("rotate-domain")
        self.assertEqual(rc, 0)
        self.assertEqual([p["chat_id"] for _, p in self.calls], [OWNER, 1004])
        self.assertEqual([m[0] for m in mails], ["dan@example.org"])

    def test_ip_change_can_skip_users(self):
        rc, mails = self.run_notify("ip-changed", "NOTIFY_USERS_ON_IP_CHANGE=no\n")
        self.assertEqual(rc, 0)
        self.assertEqual([p["chat_id"] for _, p in self.calls], [OWNER])
        self.assertEqual(mails, [])

    def test_english(self):
        self.run_notify("rotate-domain", "BOT_LANG=en\n")
        self.assertIn("The address has changed", self.calls[1][1]["text"])

    def test_missing_links_file(self):
        self.links.unlink()
        with mock.patch.object(bot, "log"):
            rc, mails = self.run_notify("rotate-port")
        self.assertEqual(rc, 0)
        self.assertIn(bot.T("no_links"), self.calls[1][1]["text"])


class TestMail(unittest.TestCase):
    def test_ssl_and_starttls(self):
        cfg = make_cfg({"SMTP_HOST": "smtp.example.org", "SMTP_USER": "u@example.org", "SMTP_PASSWORD": "pw"})
        with mock.patch("smtplib.SMTP_SSL") as s:
            self.assertTrue(bot.send_mail(cfg, "a@example.org", "subj", "body"))
        s.assert_called_once()
        self.assertEqual(s.call_args.args[:2], ("smtp.example.org", 465))
        server = s.return_value
        server.login.assert_called_once_with("u@example.org", "pw")
        sent = server.send_message.call_args.args[0]
        self.assertEqual((sent["From"], sent["To"], sent["Subject"]), ("u@example.org", "a@example.org", "subj"))

        cfg.env["SMTP_PORT"] = "587"
        with mock.patch("smtplib.SMTP") as s:
            self.assertTrue(bot.send_mail(cfg, "a@example.org", "subj", "body"))
        s.return_value.starttls.assert_called_once()

    def test_no_smtp_configured(self):
        with mock.patch("smtplib.SMTP_SSL") as s:
            self.assertFalse(bot.send_mail(make_cfg(), "a@example.org", "s", "b"))
        s.assert_not_called()


if __name__ == "__main__":
    unittest.main()
