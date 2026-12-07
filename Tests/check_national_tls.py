"""Verify national and public TLS chains in a signed Development browser."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.parse import urlsplit

from check_dzen_retry import tls_context
from check_webrtc import native_test_profile, wait_for


NATIONAL_ISSUER = "Russian Trusted Sub CA"
NATIONAL_SITES = ("https://pass.rzd.ru/", "https://www.sberbank.ru/", "https://www.vtb.ru/")
RZD = "https://www.rzd.ru/"
YANDEX_SEARCH = "https://yandex.ru/search/?text=%D0%A0%D0%96%D0%94"
YANDEX_PROMO = ("https://ya.ru/project/browser/error3/index_pp_bro_dencoder"
                "?utm_term=https%3A%2F%2Fwww.rzd.ru%2F&from=serp_land_no_serts")


def page_information(command, tab):
    return command("cdp", {
        "tab": tab,
        "method": "TAIGA.pageTools",
        "params": {"operation": "information"},
    })


def check_tls(command, url, *, issuer=None, error=None):
    tab = command("open", {"url": url, "background": True})["id"]
    try:
        def result():
            for event in reversed(command("diagnostics", {})):
                if event.get("tab") != tab or event.get("phase") != "failed":
                    continue
                if event.get("code") in range(-299, -199):
                    return {"error": event["message"]}
            info = page_information(command, tab)
            if info.get("secure"):
                return {key: info[key] for key in ("url", "issuer", "certificateErrors")}

        outcome = wait_for(result)
        if error is not None:
            assert outcome == {"error": error}, (url, outcome)
        else:
            assert outcome.get("certificateErrors") == 0, (url, outcome)
            assert urlsplit(outcome["url"]).hostname == urlsplit(url).hostname, (url, outcome)
            if issuer is not None:
                assert outcome["issuer"] == issuer, (url, outcome)
        return outcome
    finally:
        command("close", {"tab": tab})


def check_untrusted_certificate(command):
    with TemporaryDirectory(prefix="taiga-tls-fixture-") as directory:
        context, _ = tls_context(Path(directory), ("localhost",))
        with ThreadingHTTPServer(("127.0.0.1", 0), BaseHTTPRequestHandler) as server:
            server.socket = context.wrap_socket(server.socket, server_side=True)
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                return check_tls(command, f"https://localhost:{server.server_port}/",
                                 error="ERR_CERT_AUTHORITY_INVALID")
            finally:
                server.shutdown()
                thread.join()


def check_yandex_search(command):
    # A directly opened Yandex page keeps its own address.
    check_tls(command, YANDEX_PROMO)
    tab = command("open", {"url": YANDEX_SEARCH})["id"]

    def elements(params):
        return command("cdp", {"tab": tab, "method": "TAIGA.elements", "params": params})

    def passenger_link():
        listing = elements({"operation": "list", "role": "link", "name": "Пассажирам"})
        match = next((item for item in listing["elements"] if item["name"] == "Пассажирам"), None)
        if match:
            return listing["snapshot"], match["ref"]

    snapshot, ref = wait_for(passenger_link)
    previous_tabs = {row["id"] for row in command("tabs", {})}
    previous_tabs.update(event["tab"] for event in command("diagnostics", {}))
    assert elements({"operation": "click", "snapshot": snapshot, "ref": ref})["performed"]

    def destination_commit():
        events = command("diagnostics", {})
        offer_path = YANDEX_PROMO.partition("?")[0] + "?"
        result_tabs = {event["tab"] for event in events
                       if event["tab"] not in previous_tabs and event.get("phase") == "created"
                       and (event.get("requestedURL") == RZD
                            or event.get("requestedURL", "").startswith(offer_path))}
        return next((event for event in reversed(events)
                     if event["tab"] in result_tabs and event.get("phase") == "committed"
                     and event.get("url", "").startswith("https://")), None)

    committed = wait_for(destination_commit)
    try:
        info = wait_for(lambda: page_information(command, committed["tab"]))
    except TimeoutError as error:
        raise AssertionError(("Result tab unavailable", committed)) from error
    assert info["url"] == RZD and info["secure"] and info["issuer"] == NATIONAL_ISSUER, info
    return {"url": info["url"], "issuer": info["issuer"], "httpStatus": committed["httpStatus"]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--yandex-search", action="store_true")
    args = parser.parse_args()
    with native_test_profile(args.app) as (command, _):
        report = {"build": command("status", {})["build"]}
        report["national"] = [check_tls(command, url, issuer=NATIONAL_ISSUER) for url in NATIONAL_SITES]
        report["public"] = check_tls(command, "https://example.org/")
        report["untrusted"] = check_untrusted_certificate(command)
        if args.yandex_search:
            report["yandexSearch"] = check_yandex_search(command)
    print(json.dumps(report, indent=2))
