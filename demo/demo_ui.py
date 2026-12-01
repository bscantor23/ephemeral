# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright==1.48.0"]
# ///
"""Demo automática de Ephemeral sobre la interfaz web.

Abre dos ventanas de Chrome (Alice a la izquierda, Bob a la derecha) y una
franja inferior que narra cada paso. Todo se hace desde la UI real servida en
http://localhost:3000; los ataques A3/A4 se simulan modificando la base de
datos y A1/A2 reiniciando la API en modo malicioso.

Uso (con `docker compose up -d` corriendo):

    uv run demo/demo_ui.py              # demo completa, con pausas para el video
    uv run demo/demo_ui.py --lectura 1.5          # 50 % más de tiempo para leer
    uv run demo/demo_ui.py --paso-a-paso          # avanza con Enter al final de cada caso
    uv run demo/demo_ui.py --rapido     # sin pausas largas
    uv run demo/demo_ui.py --sin-ataques-servidor   # omite A1/A2 (no reinicia la API)
"""

from __future__ import annotations

import argparse
import asyncio
import html
import os
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

from playwright.async_api import Browser, Page, Playwright, async_playwright

ROOT = Path(__file__).resolve().parent.parent
URL = os.environ.get("DEMO_URL", "http://localhost:3000")
PASSWORD = "demo-password-123"
USERS = {"alice": "Alice", "bob": "Bob", "mallory": "Mallory"}

SCREEN_W, SCREEN_H = 1920, 1080
APP_H = 820
NARRATOR_H = SCREEN_H - APP_H



# --------------------------------------------------------------------- shell


def env_file() -> dict[str, str]:
    values: dict[str, str] = {}
    path = ROOT / ".env"
    if path.exists():
        for line in path.read_text().splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                k, v = line.split("=", 1)
                values[k.strip()] = v.strip()
    return values


ENV = env_file()
DB_USER = ENV.get("POSTGRES_USER", "ephemeral")
DB_NAME = ENV.get("POSTGRES_DB", "ephemeral")
API_PORT = ENV.get("API_PORT", "8000")


def sql(query: str) -> str:
    out = subprocess.run(
        ["docker", "compose", "exec", "-T", "db", "psql", "-U", DB_USER, "-d", DB_NAME, "-At", "-F", "|", "-c", query],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    return out.stdout.strip()


def sql_table(query: str) -> str:
    out = subprocess.run(
        ["docker", "compose", "exec", "-T", "db", "psql", "-U", DB_USER, "-d", DB_NAME, "-c", query],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    return out.stdout.rstrip()


def user_id(username: str) -> str:
    return sql(f"SELECT id FROM users WHERE username = '{username}'")


def restart_api(mode: str = "off") -> None:
    env = {**os.environ, "MALICIOUS_MODE": mode}
    if mode != "off":
        env |= {"MALICIOUS_TARGET_USERNAME": "bob", "MALICIOUS_ATTACKER_USERNAME": "mallory"}
    else:
        env |= {"MALICIOUS_TARGET_USERNAME": "", "MALICIOUS_ATTACKER_USERNAME": ""}
    subprocess.run(["docker", "compose", "up", "-d", "api"], cwd=ROOT, env=env, check=True, capture_output=True)
    # Al recrear la API cambia su IP y Nginx sigue usando la anterior (502).
    subprocess.run(["docker", "compose", "restart", "client"], cwd=ROOT, check=True, capture_output=True)
    deadline = time.time() + 90
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(f"{URL}/api/docs", timeout=2) as r:
                if r.status == 200:
                    time.sleep(2)  # margen para que los clientes reconecten el WebSocket
                    return
        except OSError:
            pass
        time.sleep(1)
    raise RuntimeError("La API no respondió después del reinicio")


def api_mode() -> str:
    out = subprocess.run(
        ["docker", "compose", "exec", "-T", "api", "printenv", "MALICIOUS_MODE"],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    return out.stdout.strip() or "off"


# ---------------------------------------------------------------- narrador


NARRATOR_HTML = """<!doctype html><html><head><meta charset="utf-8"><title>Ephemeral · demo</title>
<style>
  :root { color-scheme: dark; }
  body { margin: 0; background: #0b1416; color: #e6f2f1; font: 18px/1.4 system-ui, sans-serif;
         display: grid; grid-template-columns: 1fr 1.1fr; gap: 24px; padding: 14px 24px; box-sizing: border-box; height: 100vh; }
  #step { color: #5eead4; font-size: 15px; letter-spacing: .08em; text-transform: uppercase; }
  #title { font-size: 26px; font-weight: 650; margin: 2px 0 6px; }
  #text { color: #b8cfcd; }
  #title.ok { color: #86efac; } #title.bad { color: #fca5a5; }
  pre { margin: 0; background: #020617; border: 1px solid #1e3a3a; border-radius: 8px; padding: 10px 12px;
        font: 13px/1.35 ui-monospace, monospace; color: #a7f3d0; overflow: hidden; white-space: pre-wrap; word-break: break-all; }
  pre:empty { display: none; }
</style></head><body>
<div><div id="step"></div><div id="title"></div><div id="text"></div></div>
<pre id="out"></pre>
</body></html>"""


class Narrator:
    def __init__(self, page: Page | None, pause: float, reading: float, manual: bool) -> None:
        self.page = page
        self.pause = pause
        self.reading = reading
        self.manual = manual
        self.n = 0
        self.results: list[tuple[str, str, bool]] = []

    async def step(self, title: str, text: str = "", out: str = "", tone: str = "") -> None:
        self.n += 1
        print(f"\n\033[1;36m[{self.n:02d}] {title}\033[0m")
        if text:
            print(f"     {text}")
        if out:
            print(out)
        if self.page:
            await self.page.evaluate(
                """([s, t, x, o, tone]) => {
                    document.getElementById('step').textContent = s;
                    const el = document.getElementById('title'); el.textContent = t; el.className = tone;
                    document.getElementById('text').innerHTML = x;
                    document.getElementById('out').textContent = o;
                }""",
                [f"Paso {self.n}", title, html.escape(text).replace("\n", "<br>"), out, tone],
            )
        # Tiempo para leer lo que se acaba de mostrar (~15 caracteres por segundo).
        words = len(title) + len(text) + len(out) // 3
        await asyncio.sleep(min(15.0, 1.0 + words / 15) * self.reading)

    async def wait(self, factor: float = 1.0) -> None:
        if self.manual:
            print("\033[2m     (Enter para continuar)\033[0m", end="", flush=True)
            await asyncio.get_running_loop().run_in_executor(None, sys.stdin.readline)
            return
        await asyncio.sleep(self.pause * factor)

    async def terminal(self, attack: str, title: str) -> None:
        """Ejecuta el script de consola del ataque y lo muestra en la terminal y en la franja."""
        script = next((ROOT / "attacks").glob(f"attack_{attack.lower()}_*.py"))
        print(f"\n\033[1;33m$ cd server && uv run python ../attacks/{script.name}\033[0m")
        proc = subprocess.run(
            ["uv", "run", "python", str(script)], cwd=ROOT / "server", capture_output=True, text=True
        )
        lines = (proc.stdout + proc.stderr).rstrip().splitlines()
        for line in lines:  # se imprime de a poco para que se alcance a seguir
            print(line, flush=True)
            await asyncio.sleep(0.06 * self.reading)
        ok = proc.returncode == 0
        self.results.append((attack, title, ok))
        start = next((i for i, l in enumerate(lines) if "ATAQUE DETENIDO" in l), max(0, len(lines) - 6))
        summary = [l for l in lines[start:] if not l.startswith("====")][:9]
        await self.step(
            f"{attack} · Prueba de consola ({script.name})",
            "El mismo ataque, reproducido con el script de la carpeta attacks/.",
            out="\n".join(summary),
            tone="ok" if ok else "bad",
        )
        await self.wait()



# ------------------------------------------------------------------ ventanas


class App:
    """Una ventana de Chrome con la app de un usuario."""

    def __init__(self, name: str, browser: Browser, page: Page) -> None:
        self.name = name
        self.browser = browser
        self.page = page

    @classmethod
    async def open(cls, pw: Playwright, name: str, x: int, y: int, w: int, h: int, headless: bool, slow: int) -> "App":
        browser = await pw.chromium.launch(
            channel="chrome",
            headless=headless,
            slow_mo=slow,
            args=[f"--window-position={x},{y}", f"--window-size={w},{h}", "--ozone-platform=x11"],
        )
        ctx = await browser.new_context(
            no_viewport=not headless, viewport={"width": w, "height": h - 90} if headless else None
        )
        page = await ctx.new_page()
        page.on("console", lambda m: m.type == "error" and print(f"     [{name}] consola: {m.text[:300]}"))
        page.on("pageerror", lambda e: print(f"     [{name}] error: {e}"))
        await page.goto(URL)
        await page.wait_for_selector("flt-semantics-placeholder", state="attached", timeout=60_000)
        await page.locator("flt-semantics-placeholder").dispatch_event("click")
        await page.wait_for_selector("flt-semantics-host flt-semantics", state="attached", timeout=10_000)
        return cls(name, browser, page)

    # --- primitivas

    def button(self, name: str):
        return self.page.get_by_role("button", name=name, exact=True)

    async def tap(self, name: str, role: str = "button") -> None:
        await self.page.get_by_role(role, name=name, exact=True).first.click(force=True)

    async def tap_text(self, text: str) -> None:
        await self.page.locator("flt-semantics[flt-tappable]", has_text=text).last.click(force=True)

    async def type_into(self, label: str, text: str, enter: bool = False) -> None:
        field = self.page.locator(f'input[aria-label="{label}"], textarea[aria-label="{label}"]').first
        await field.click(force=True)
        # Flutter conecta su campo de edición un instante después del foco.
        await self.page.wait_for_function(
            "() => document.activeElement && ['INPUT', 'TEXTAREA'].includes(document.activeElement.tagName)",
            timeout=10_000,
        )
        await self.page.wait_for_timeout(350)
        await self.page.keyboard.type(text, delay=35)
        if enter:
            await self.page.keyboard.press("Enter")

    async def see(self, text: str, timeout: float = 30_000, exact: bool = False) -> None:
        """Espera un texto visible (contenido o etiqueta accesible de Flutter)."""
        await self.page.wait_for_function(
            """([t, exact]) => [...document.querySelectorAll('flt-semantics-host *')].some(e => {
                   const vals = [e.getAttribute('aria-label') || ''];
                   if (!e.children.length) vals.push(e.textContent || '');
                   return vals.some(v => exact ? v.trim() === t : v.includes(t));
               })""",
            arg=[text, exact],
            timeout=timeout,
        )

    async def back(self) -> None:
        """Vuelve una pantalla atrás si hay a dónde volver."""
        back = self.page.get_by_role("button", name="Back")
        if await back.count():
            await back.first.click(force=True)
            await self.page.wait_for_timeout(400)

    async def home(self) -> None:
        for _ in range(4):
            if not await self.page.get_by_role("button", name="Back").count():
                return
            await self.back()

    async def chat_ready(self) -> None:
        await self.button("Número de seguridad").first.wait_for(state="attached", timeout=30_000)

    async def safety_number(self) -> str:
        """Lee los 60 dígitos del número de seguridad que muestra la pantalla."""
        js = """() => {
            for (const e of document.querySelectorAll('flt-semantics-host *')) {
                if (e.children.length) continue;
                const groups = (e.textContent || '').trim().split(/\\s+/);
                if (groups.length === 12 && groups.every(g => /^\\d{5}$/.test(g))) return groups.join(' ');
            }
            return null;
        }"""
        handle = await self.page.wait_for_function(js, timeout=30_000)
        return await handle.json_value()

    # --- flujos de la app

    async def register(self, username: str, display: str) -> None:
        await self.tap("Crear cuenta", role="radio")
        await self.type_into("Usuario", username)
        await self.type_into("Nombre visible", display)
        await self.type_into("Contraseña", PASSWORD)
        await self.type_into("Confirmar contraseña", PASSWORD)
        await self.tap("Crear cuenta")
        await self.see(f"@{username}", timeout=90_000, exact=True)

    async def login(self, username: str) -> None:
        await self.type_into("Usuario", username)
        await self.type_into("Contraseña", PASSWORD)
        await self.tap("Entrar")
        await self.see(f"@{username}", timeout=90_000, exact=True)

    async def logout(self) -> None:
        await self.home()
        await self.tap("Ajustes")
        await self.tap_text("Cerrar sesión")
        await self.see("Crear cuenta")

    async def new_chat(self, username: str) -> None:
        await self.tap("Nuevo chat")
        await self.type_into("Buscar por usuario o nombre", username)
        await self.page.wait_for_timeout(800)
        await self.tap_text(f"@{username}")
        # El contacto queda en la lista; el chat se abre desde ahí.
        await self.see("@" + username)
        await self.page.wait_for_timeout(1000)

    async def open_chat(self, display: str) -> None:
        await self.home()
        await self.tap_text(display)
        await self.chat_ready()

    async def send(self, text: str) -> None:
        """Escribe y envía; espera a que el servidor tenga el mensaje (el texto de las
        burbujas no está en el árbol de accesibilidad de Flutter)."""
        query = (
            "SELECT count(*) FROM messages m JOIN users u ON u.id = m.sender_id "
            f"WHERE u.username = '{self.name}'"
        )
        before = int(sql(query) or 0)
        await self.type_into("Mensaje cifrado", text, enter=True)
        deadline = time.time() + 30
        while int(sql(query) or 0) <= before:
            if time.time() > deadline:
                raise RuntimeError(f"{self.name}: el mensaje no llegó al servidor")
            await asyncio.sleep(0.5)

    async def debug_dump(self, folder: Path) -> None:
        folder.mkdir(parents=True, exist_ok=True)
        await self.page.screenshot(path=folder / f"{self.name}.png")
        (folder / f"{self.name}.html").write_text(await self.page.locator("flt-semantics-host").inner_html())


# --------------------------------------------------------------------- demo


async def run(args: argparse.Namespace) -> None:
    if not args.sin_reset:
        sql("DELETE FROM users WHERE username IN ('alice', 'bob', 'mallory')")
    if not args.sin_ataques_servidor and api_mode() != "off":
        restart_api("off")

    # Menos de 900 px de ancho: la app usa la vista de un panel (como en móvil).
    half = SCREEN_W // 2
    app_w = 880
    async with async_playwright() as pw:
        narrator_page = None
        narrator_browser = None
        if not args.headless:
            narrator_browser = await pw.chromium.launch(
                channel="chrome",
                headless=False,
                args=[f"--window-position=0,{APP_H}", f"--window-size={SCREEN_W},{NARRATOR_H}", "--ozone-platform=x11"],
            )
            narrator_page = await (await narrator_browser.new_context(no_viewport=True)).new_page()
            await narrator_page.set_content(NARRATOR_HTML)
        say = Narrator(
            narrator_page,
            0.3 if args.rapido else args.pausa,
            0.0 if args.rapido else args.lectura,
            args.paso_a_paso,
        )

        alice = await App.open(pw, "alice", (half - app_w) // 2, 0, app_w, APP_H, args.headless, args.slow)
        bob = await App.open(pw, "bob", half + (half - app_w) // 2, 0, app_w, APP_H, args.headless, args.slow)
        apps = [alice, bob]

        try:
            # 1. Registro ---------------------------------------------------
            await say.step(
                "Registro de Alice y Bob",
                "Cada navegador genera sus claves de identidad (ECDSA y ECDH P-256) y su signed prekey. "
                "Al servidor solo llegan las claves públicas.",
            )
            await asyncio.gather(alice.register("alice", "Alice"), bob.register("bob", "Bob"))
            keys = sql_table(
                "SELECT username, left(password_hash, 40) || '…' AS password_hash FROM users ORDER BY username"
            )
            await say.step("Cuentas creadas", "El servidor guarda la contraseña como hash Argon2id.", out=keys, tone="ok")
            await say.wait()

            # 2. Mensaje en tiempo real --------------------------------------
            await say.step(
                "Alice inicia un chat con Bob",
                "Descarga el bundle público de Bob, verifica la firma de su signed prekey y hace X3DH.",
            )
            await alice.new_chat("bob")
            await alice.open_chat("Bob")
            await say.wait(0.5)
            await alice.send("Hola Bob, este mensaje va cifrado de extremo a extremo")
            await bob.see("Hola Bob, este mensaje va cifrado")
            await say.wait(0.5)
            await bob.open_chat("Alice")
            await say.step("Bob lo recibe por WebSocket y lo descifra", tone="ok")
            await bob.send("Hola Alice, te leo")
            await asyncio.sleep(1.5)
            await say.wait()

            # 3. Número de seguridad -----------------------------------------
            await say.step(
                "Número de seguridad",
                "Ambos calculan un número a partir de las dos claves de identidad. Si coincide, nadie se "
                "interpuso, ni siquiera el servidor.",
            )
            await asyncio.gather(alice.tap("Número de seguridad"), bob.tap("Número de seguridad"))
            n_alice, n_bob = await asyncio.gather(alice.safety_number(), bob.safety_number())
            same = n_alice == n_bob
            await say.step(
                "Los números coinciden" if same else "Los números NO coinciden",
                "Cada uno pega el número del otro en «Comparar» y marca el contacto como verificado.",
                out=f"Alice ve: {n_alice}\nBob ve:   {n_bob}",
                tone="ok" if same else "bad",
            )
            await alice.type_into("Pega aquí el número que te envió", n_bob)
            await alice.tap("Comparar")
            await alice.see("Los números coinciden")
            await bob.type_into("Pega aquí el número que te envió", n_alice)
            await bob.tap("Comparar")
            await bob.see("Los números coinciden")
            await asyncio.gather(alice.tap("Marcar como verificado"), bob.tap("Marcar como verificado"))
            await asyncio.gather(alice.see("Verificado", exact=True), bob.see("Verificado", exact=True))
            await say.wait()
            await asyncio.gather(alice.back(), bob.back())

            # 4. Mensaje diferido --------------------------------------------
            await say.step("Mensaje diferido", "Bob cierra sesión. Alice le escribe mientras está desconectado.")
            await bob.back()
            await bob.logout()
            offline_text = "Te escribo mientras estás desconectado"
            await alice.send(offline_text)
            bob_id = user_id("bob")
            pending = sql_table(
                "SELECT msg_num, left(ciphertext, 48) || '…' AS ciphertext, delivered_at "
                f"FROM messages WHERE recipient_id = '{bob_id}' AND delivered_at IS NULL"
            )
            await say.step(
                "El servidor guarda el mensaje pendiente",
                "Solo tiene el texto cifrado; no puede leerlo.",
                out=pending,
            )
            # El atacante "captura" este mensaje para repetirlo en A4.
            captured = sql(
                "SELECT id, chat_session_id, sender_id, recipient_id, protocol_version, msg_num, "
                "coalesce(ephemeral_pub, ''), coalesce(signed_prekey_id::text, ''), ciphertext "
                f"FROM messages WHERE recipient_id = '{bob_id}' AND delivered_at IS NULL "
                "ORDER BY created_at DESC LIMIT 1"
            ).split("|")
            await say.wait()
            await say.step("Bob vuelve a entrar", "Al iniciar sesión pide los mensajes pendientes y los descifra.")
            await bob.login("bob")
            await bob.see(offline_text)
            await bob.open_chat("Alice")
            await say.step("Mensaje diferido entregado", tone="ok")
            await say.wait()

            # 5. A3: alteración ----------------------------------------------
            await say.step("A3 · Mensaje alterado", "Bob sale otra vez y Alice envía un mensaje nuevo.")
            await bob.back()
            await bob.logout()
            await alice.send("Este mensaje lo va a alterar el servidor")
            msg_id, before = sql(
                f"SELECT id, ciphertext FROM messages WHERE recipient_id = '{bob_id}' AND delivered_at IS NULL "
                "ORDER BY created_at DESC LIMIT 1"
            ).split("|")
            pos = 30
            flipped = "B" if before[pos - 1] == "A" else "A"
            sql(
                f"UPDATE messages SET ciphertext = overlay(ciphertext placing '{flipped}' from {pos} for 1) "
                f"WHERE id = '{msg_id}'"
            )
            after = sql(f"SELECT ciphertext FROM messages WHERE id = '{msg_id}'")
            await say.step(
                "A3 · El servidor cambia un carácter del texto cifrado",
                "UPDATE messages SET ciphertext = … (un solo byte distinto)",
                out=f"antes:   {before[:60]}…\ndespués: {after[:60]}…\n         {' ' * (pos - 1)}^",
                tone="bad",
            )
            await say.wait()
            await bob.login("bob")
            await bob.see("Mensaje rechazado")
            await bob.open_chat("Alice")
            await bob.see("Mensaje alterado")
            await say.step(
                "A3 · Rechazado",
                "La etiqueta AES-256-GCM no coincide: Bob descarta el mensaje y lo muestra como alterado.",
                tone="ok",
            )
            await say.wait()
            await say.terminal("A3", "Texto cifrado alterado")

            # 6. A4: replay --------------------------------------------------
            await say.step(
                "A4 · Replay",
                "El atacante vuelve a entregar a Bob el mensaje diferido que capturó antes, con otro id.",
            )
            await bob.back()
            await bob.logout()
            (_, chat_sid, sender, recipient, version, msg_num, eph, spk, ct) = captured
            sql(
                "INSERT INTO messages (id, chat_session_id, sender_id, recipient_id, protocol_version, msg_num, "
                "ephemeral_pub, signed_prekey_id, ciphertext) VALUES (gen_random_uuid(), "
                f"'{chat_sid}', '{sender}', '{recipient}', {version}, {msg_num}, "
                f"{repr(eph) if eph else 'NULL'}, {repr(spk) if spk else 'NULL'}, '{ct}')"
            )
            await say.step(
                "A4 · Copia insertada en la cola de Bob",
                out=sql_table(
                    "SELECT id, msg_num, left(ciphertext, 40) || '…' AS ciphertext FROM messages "
                    f"WHERE recipient_id = '{bob_id}' AND delivered_at IS NULL"
                ),
                tone="bad",
            )
            await say.wait()
            await bob.login("bob")
            await bob.see("Mensaje rechazado")
            await bob.open_chat("Alice")
            await bob.see("Mensaje repetido")
            await say.step(
                "A4 · Rechazado",
                f"El msg_num {msg_num} ya se había recibido: el cliente lo descarta como replay.",
                tone="ok",
            )
            await say.wait()
            await say.terminal("A4", "Replay")

            # 7. A5: volcado de la base --------------------------------------
            dump = sql_table(
                "SELECT u.username AS para, m.msg_num, left(m.ciphertext, 56) || '…' AS ciphertext "
                "FROM messages m JOIN users u ON u.id = m.recipient_id ORDER BY m.created_at"
            )
            await say.step(
                "A5 · Volcado de la base de datos",
                "Quien tenga la base completa solo ve textos cifrados, claves públicas y hashes.",
                out=dump,
            )
            await say.wait(1.5)
            await say.terminal("A5", "Volcado de la base de datos")

            # A6 no tiene efecto visible en la interfaz: solo se ve en consola.
            await say.step(
                "A6 · Forward secrecy",
                "Si se filtra la clave del mensaje actual, los mensajes anteriores siguen protegidos: "
                "el ratchet HMAC es de un solo sentido y las claves usadas se borran.",
            )
            await say.terminal("A6", "Forward secrecy")

            # 8-9. A1 / A2: servidor malicioso -------------------------------
            if not args.sin_ataques_servidor:
                await say.step("Se registra Mallory", "Cuenta del atacante. Sus claves públicas las usará el servidor.")
                mallory = await App.open(pw, "mallory", (SCREEN_W - app_w) // 2, 80, app_w, APP_H - 160, args.headless, args.slow)
                await mallory.register("mallory", "Mallory")
                await mallory.browser.close()
                await asyncio.gather(alice.back(), bob.back())

                await say.step(
                    "A1 · Servidor sustituye la signed prekey de Bob",
                    "Se reinicia la API con MALICIOUS_MODE=swap_spk. Alice vuelve a abrir el chat.",
                    tone="bad",
                )
                restart_api("swap_spk")
                await alice.open_chat("Bob")
                await alice.see("no tienen una firma válida")
                await say.step(
                    "A1 · Detectado",
                    "La signed prekey no está firmada por la identidad de Bob: el cliente la rechaza.",
                    out=subprocess.run(
                        "docker compose logs api | grep MALICIOUS_MODE | tail -2",
                        shell=True, cwd=ROOT, capture_output=True, text=True,
                    ).stdout.strip(),
                    tone="ok",
                )
                await say.wait()
                await say.terminal("A1", "Sustitución de la signed prekey")
                await alice.back()

                await say.step(
                    "A2 · Servidor sustituye la identidad completa de Bob",
                    "MALICIOUS_MODE=swap_identity: entrega las claves de Mallory, con firmas válidas.",
                    tone="bad",
                )
                restart_api("swap_identity")
                await alice.open_chat("Bob")
                await alice.see("cambió")
                await say.step(
                    "A2 · Detectado",
                    "Alice guardó la identidad real de Bob (TOFU). Aparece la alerta roja y el envío queda bloqueado.",
                    tone="ok",
                )
                await say.wait()
                await asyncio.gather(alice.tap("Número de seguridad"), bob.tap("Número de seguridad"))
                n_alice, n_bob = await asyncio.gather(alice.safety_number(), bob.safety_number())
                await say.step(
                    "A2 · Los números de seguridad ya no coinciden",
                    "Comparándolos por otro canal, Alice y Bob descubren la suplantación.",
                    out=f"Alice ve: {n_alice}\nBob ve:   {n_bob}",
                    tone="ok" if n_alice != n_bob else "bad",
                )
                await say.wait(1.5)
                await say.terminal("A2", "Sustitución de la identidad")

                await say.step("Se restaura el servidor normal", "MALICIOUS_MODE=off")
                restart_api("off")
            else:
                await say.terminal("A1", "Sustitución de la signed prekey")
                await say.terminal("A2", "Sustitución de la identidad")

            table = "\n".join(
                f"{'OK   ' if ok else 'FALLÓ'}  {a}  {t}" for a, t, ok in sorted(say.results)
            )
            all_ok = all(ok for _, _, ok in say.results)
            await say.step(
                "Demo terminada",
                "Casos ejecutados en la interfaz y scripts de consola:",
                out=table,
                tone="ok" if all_ok else "bad",
            )
            if not args.headless:
                print("\nPresiona Enter para cerrar las ventanas…")
                await asyncio.get_running_loop().run_in_executor(None, sys.stdin.readline)
        except Exception:
            out = ROOT / "demo" / "fallo"
            for a in apps:
                await a.debug_dump(out)
            print(f"\nFalló un paso. Capturas y árbol de la UI en {out}", file=sys.stderr)
            raise
        finally:
            for a in apps:
                await a.browser.close()
            if narrator_browser:
                await narrator_browser.close()
            if not args.sin_ataques_servidor and api_mode() != "off":
                restart_api("off")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--pausa", type=float, default=5.0, help="segundos extra al terminar cada caso (default 5)")
    p.add_argument("--lectura", type=float, default=1.0,
                   help="multiplica el tiempo de lectura de cada paso (1.5 = 50%% más lento)")
    p.add_argument("--paso-a-paso", action="store_true", help="al terminar cada caso espera Enter en la terminal")
    p.add_argument("--rapido", action="store_true", help="pausas mínimas")
    p.add_argument("--slow", type=int, default=120, help="ms de retardo entre acciones del navegador")
    p.add_argument("--headless", action="store_true", help="sin ventanas (para probar el script)")
    p.add_argument("--sin-reset", action="store_true", help="no borra alice/bob/mallory antes de empezar")
    p.add_argument("--sin-ataques-servidor", action="store_true", help="omite A1/A2")
    asyncio.run(run(p.parse_args()))


if __name__ == "__main__":
    main()
