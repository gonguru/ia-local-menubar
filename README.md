# IA Local MenuBar (macOS)

Control minimalista y 100 % nativo (Swift + AppKit) en la barra de estado de macOS para gestionar **Ollama** de forma local y privada con un **semáforo clickable (Verde / Amarillo / Rojo)**, indicador del **modelo activo**, **% de contexto usado**, **RAM en GPU** y **temporizador de descarga**.

Diseñado para usarse junto con **Brave Leo (Bring Your Own Model)** o cualquier cliente compatible con la API de OpenAI sin dejar procesos consumiendo memoria cuando no los necesitas.

---

## Características

### Semáforo en la barra de estado (sin icono en el Dock)
* **🟢 Verde — Siempre activa (investigación):** Mantiene el modelo cargado en GPU (`OLLAMA_KEEP_ALIVE=-1`) aunque pasen más de 5 minutos sin actividad. Ideal para sesiones largas de lectura o investigación.
* **🟡 Amarillo — Modo espera (5 min):** Mantiene el servidor listo y descarga automáticamente el modelo de la RAM tras 5 minutos sin uso (`OLLAMA_KEEP_ALIVE=5m`), mostrando la cuenta regresiva en el menú.
* **🔴 Rojo — Apagada totalmente:** Detiene por completo `ollama` y `llama-server` (`0 % RAM / 0 % CPU`).

### Telemetría minimalista en vivo
* Barra superior: punto de color + modelo y porcentaje de contexto usado (ej. `gemma3:4b · 12%`) o `OFF` en rojo.
* Menú desplegable:
  * Modelo activo y selector rápido para cambiar entre modelos instalados en Ollama.
  * Contexto usado en tokens y porcentaje (`tokens / 8,192`).
  * Memoria usada en GPU/RAM (GB).
  * Estado del temporizador (`Permanente` o cuenta regresiva `Descarga RAM en: Xm Ys`).
  * Botón **Liberar RAM ahora**, interruptor **Exponer en red local (LAN)** (con copia rápida de la URL LAN en 1 clic cuando está activo) y opción **Abrir icono al iniciar Mac** (arranca en estado Rojo sin encender Ollama).

### Privacidad y rendimiento por defecto
El script `Scripts/ia-local` inicia Ollama con:
* `OLLAMA_HOST=127.0.0.1:11434` por defecto (solo accesible localmente; cambia a `0.0.0.0:11434` solo cuando activas **Exponer en red local (LAN)**).
* `OLLAMA_ORIGINS="chrome-untrusted://*,brave://*,chrome-extension://*"` (bloquea acceso desde sitios web externos).
* `OLLAMA_NO_CLOUD=1` (100 % offline).
* `OLLAMA_FLASH_ATTENTION=1`, `OLLAMA_KV_CACHE_TYPE=q8_0`, `OLLAMA_CONTEXT_LENGTH=8192` y `OLLAMA_MAX_LOADED_MODELS=1` (solo 1 modelo en RAM a la vez).

---

## Requisitos

* macOS 13+ (optimizado para Apple Silicon).
* [Homebrew](https://brew.sh/) y **Ollama** instalado sin servicio automático:
  ```bash
  brew install ollama
  ollama pull gemma3:4b
  ```
* Xcode Command Line Tools (`xcode-select --install`) solo si vas a compilar desde el código fuente.

---

## Instalación

### Opción 1: Instalador `.dmg`
1. Abre `dist/IA-Local.dmg` (generado por `./build.sh`).
2. Arrastra **`IA Local.app`** a **`Applications`**.
3. Abre **`IA Local`** desde Aplicaciones o Spotlight (`Cmd + Espacio`).

### Opción 2: Compilar desde el código fuente
```bash
./build.sh
```
Esto compila el binario nativo en `build/IA Local.app`, empaqueta `Scripts/ia-local` dentro de la app, firma ad-hoc con `codesign` y genera el instalador listo en `dist/IA-Local.dmg`.

---

## Conexión con Brave Leo (BYOM)

1. Pon el semáforo en **🟢 Verde** o **🟡 Amarillo**.
2. En Brave, abre `brave://settings/leo-ai` → **Bring your own model** → **Añadir nuevo modelo**:
   * **Label:** `Gemma 3 Local`
   * **Model request name:** `gemma3:4b`
   * **Server endpoint:** `http://127.0.0.1:11434/v1/chat/completions`
   * **Context size:** `8192`
   * **API Key:** vacío *(o `local` si Brave exige texto)*

---

## Uso local y en red doméstica (LAN)

### Uso local (desde este Mac)
* **Terminal interactiva:**
  ```bash
  ollama run gemma3:4b
  ```
* **API compatible con OpenAI (`curl`, Python, VS Code, Obsidian, etc.):**
  ```bash
  curl http://127.0.0.1:11434/v1/chat/completions \
    -H "Content-Type: application/json" \
    -d '{"model":"gemma3:4b","messages":[{"role":"user","content":"Hola"}]}'
  ```

### Uso desde otros dispositivos de tu casa (LAN)
1. Activa **`Exponer en red local (LAN)`** en el menú del semáforo (o ejecuta `ia-local lan-on`).
2. Usa **`Copiar URL LAN`** en el menú para obtener tu dirección (ej. `http://192.168.0.105:11434`).
3. Desde otro equipo/celular en tu misma Wi-Fi doméstica, apunta al endpoint `http://<IP-DE-TU-MAC>:11434/v1/chat/completions`.

> **Seguridad:** Desactiva **Exponer en red local (LAN)** si te conectas a redes Wi-Fi públicas, ya que Ollama no exige contraseña por defecto.

---

## Uso opcional desde la terminal

También puedes copiar o enlazar `Scripts/ia-local` a `~/.local/bin/ia-local`:

```bash
ia-local green                 # Siempre activa (sin límite de tiempo)
ia-local yellow                # Modo espera (auto-descarga tras 5 min)
ia-local red                   # Apaga todo (0% RAM / 0% CPU)
ia-local unload                # Libera RAM manteniendo el servidor en espera
ia-local lan-on                # Expone Ollama en tu red local (0.0.0.0:11434)
ia-local lan-off               # Vuelve a solo este Mac (127.0.0.1:11434)
ia-local set-model gemma3:4b   # Cambia el modelo predeterminado
ia-local status                # Muestra estado, red y modelos en GPU
```

---

## Estructura del proyecto

```text
ia-local-menubar/
├── Sources/
│   └── IALocalMenuBar.swift   # App nativa Swift + AppKit (NSStatusItem + NSMenu)
├── Scripts/
│   └── ia-local               # Kill switch CLI (green / yellow / red / unload)
├── Resources/
│   └── Info.plist             # Metadatos del bundle macOS
├── build.sh                   # Compila IA Local.app y genera dist/IA-Local.dmg
├── .gitignore
└── README.md
```

## Nota técnica (macOS 27+)

En `Resources/Info.plist` se mantiene intencionalmente `LSUIElement = false` y la app cambia dinámicamente a `NSApplication.shared.setActivationPolicy(.accessory)` 0.25 s después de arrancar en `applicationDidFinishLaunching`. Esto evita que `MenuBarAgent` / `RunningBoard` en macOS 27 marque la app como `NotVisible` y oculte el menú desplegable, logrando igual un comportamiento limpio **sin icono en el Dock**.

## Ideas para futuras mejoras

* Cambiar el tamaño de contexto (`4096` / `8192` / `16384`) desde el menú.
* Personalizar el tiempo del modo **Amarillo** (5m / 10m / 15m).
* Atajo global de teclado para alternar el semáforo.
* Descargar nuevos modelos de Ollama directamente desde la app.
