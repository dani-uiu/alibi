"""Builds ios/Alibi/Resources/Localizable.xcstrings (English + Spanish) from the keys used in the
Swift sources and the Spanish table below.

Run after adding or changing user-facing text:   python ios/tools/make_strings.py
It fails if a key in the code has no Spanish translation, or a translation is no longer used.
Spanish wording follows android/app/src/main/res/values-es/strings.xml where the two apps overlap.
"""

import glob
import json
import re
import sys
from pathlib import Path

IOS = Path(__file__).resolve().parent.parent
SOURCES = IOS / "Alibi"
OUT = SOURCES / "Resources" / "Localizable.xcstrings"

BS = chr(92)
CALLS = r'(?:(?:Text|Label|Button|Toggle|Picker|Section|TextField|navigationTitle)\(|String\(localized:)\s*"'
STRING_BODY = '((?:[^"' + BS + BS + ']|' + BS + BS + '.)*)"'
PATTERN = re.compile(CALLS + STRING_BODY)

# Keys that need no translation (numbers only).
UNTRANSLATED = {"%lld"}

ES = {
    "%@ · about %@": "%1$@ · unos %2$@",
    "%lld km/h": "%lld km/h",
    "A relaxed stroll around the area with the occasional stop.": "Un paseo tranquilo por la zona con alguna parada ocasional.",
    "Area size: %lld m": "Tamaño del área: %lld m",
    "Arrived": "Llegaste",
    "Bridge connected": "Puente conectado",
    "Bridge connected, preparing iPhone…": "Puente conectado, preparando el iPhone…",
    "Bridge problem": "Problema con el puente",
    "Calculating route…": "Calculando ruta…",
    "Can't listen for the bridge": "No se puede esperar al puente",
    "Car": "Auto",
    "Clear": "Borrar",
    "Clear search": "Borrar búsqueda",
    "Collapse panel": "Contraer panel",
    "Connect the bridge first (see How to connect).": "Primero conecta el puente (consulta Cómo conectar).",
    "Connect the iPhone by USB, unlock it and tap Trust.": "Conecta el iPhone por USB, desbloquéalo y toca Confiar.",
    "Couldn't calculate the route.": "No se pudo calcular la ruta.",
    "Couldn't find a road route for some legs; using a straight line there.": "No se encontró una ruta por calles para algunos tramos; ahí se usa una línea recta.",
    "Couldn't open the developer connection": "No se pudo abrir la conexión de desarrollador",
    "Couldn't prepare developer tools": "No se pudieron preparar las herramientas de desarrollador",
    "Dismiss": "Descartar",
    "Done": "Listo",
    "Dropped pin": "Marcador",
    "Every time": "Cada vez",
    "Expand panel": "Expandir panel",
    "Following the route": "Siguiendo la ruta",
    "Help": "Ayuda",
    "Holding a fixed location": "En una ubicación fija",
    "Home": "Casa",
    "How to connect": "Cómo conectar",
    "Install alibi-bridge on the Pi or computer (see bridge/README.md).": "Instala alibi-bridge en la Pi o en la computadora (consulta bridge/README.md).",
    "Line": "Línea",
    "Lost the iPhone; retrying": "Se perdió el iPhone; reintentando",
    "Mode": "Modo",
    "More": "Más",
    "Move down": "Bajar",
    "Move up": "Subir",
    "Moves between a few rooms and stays a while in each, like a normal day at home.": "Se mueve entre algunas habitaciones y se queda un rato en cada una, como un día normal en casa.",
    "No places found": "No se encontraron lugares",
    "No wait": "Sin espera",
    "Once": "Una sola vez",
    "Open Alibi. The status turns green when the bridge is ready.": "Abre Alibi. El estado se pone verde cuando el puente está listo.",
    "Outdoors": "Al aire libre",
    "Pick a place, a route or a wander zone, and start.": "Elige un lugar, una ruta o un área para deambular, e inicia.",
    "Plug in the Pi (or a computer running alibi-bridge).": "Conecta la Pi (o una computadora con alibi-bridge).",
    "Plug the iPhone into the Pi (or run `alibi-bridge serve` on the computer).": "Conecta el iPhone a la Pi (o ejecuta `alibi-bridge serve` en la computadora).",
    "Realistic GPS jitter": "Variación de GPS realista",
    "Remove stop": "Quitar parada",
    "Retry": "Reintentar",
    "Route": "Ruta",
    "Search isn't available right now": "La búsqueda no está disponible en este momento",
    "Search places or paste coordinates": "Busca lugares o pega coordenadas",
    "Smart": "Inteligente",
    "Smart pace": "Ritmo inteligente",
    "Speeds adapt to the road instead of staying fixed": "La velocidad se adapta a la vía en lugar de ser fija",
    "Start route": "Iniciar ruta",
    "Starting…": "Iniciando…",
    "Stop": "Detener",
    "Stop options": "Opciones de la parada",
    "Stopped": "Detenido",
    "Stopping in Alibi returns the iPhone to its real location. Restarting the iPhone always does.": "Al detener en Alibi, el iPhone vuelve a su ubicación real. Reiniciar el iPhone también lo hace siempre.",
    "Store": "Tienda",
    "Style": "Estilo",
    "Tap Trust on the iPhone": "Toca Confiar en el iPhone",
    "Tap the map or search for a place to choose where the iPhone should be.": "Toca el mapa o busca un lugar para elegir dónde debe estar el iPhone.",
    "Tap the map or search to add stops. Add at least two.": "Toca el mapa o busca para agregar paradas. Agrega al menos dos.",
    "Tap the map or search to set the center of the area, then choose how to move around in it.": "Toca el mapa o busca para fijar el centro del área y luego elige cómo moverte dentro de ella.",
    "Teleport": "Punto",
    "Teleport here": "Teletransportar aquí",
    "The bridge can't see this iPhone": "El puente no ve este iPhone",
    "The bridge keeps playing while it's disconnected.": "El puente sigue reproduciendo mientras está desconectado.",
    "The bridge speaks a different protocol version. Update the app and the bridge.": "El puente usa otra versión del protocolo. Actualiza la app y el puente.",
    "The search took too long. Try again.": "La búsqueda tardó demasiado. Inténtalo de nuevo.",
    "Too many searches. Wait a moment and try again.": "Demasiadas búsquedas. Espera un momento e inténtalo de nuevo.",
    "Travel": "Desplazamiento",
    "Turn on Developer Mode": "Activa el Modo de desarrollador",
    "Turn on Developer Mode: Settings › Privacy & Security › Developer Mode, then restart the iPhone.": "Activa el Modo de desarrollador: Configuración › Privacidad y seguridad › Modo de desarrollador, y reinicia el iPhone.",
    "Wait here": "Esperar aquí",
    "Waiting at a stop · %@": "Esperando en la parada · %@",
    "Waiting for the bridge": "Esperando al puente",
    "Walk": "Caminar",
    "Walks up and down the aisles, stopping at shelves and now and then for longer.": "Recorre los pasillos, se detiene en los estantes y de vez en cuando se queda más tiempo.",
    "Wander": "Deambular",
    "Wander area": "Área para deambular",
    "Wander here": "Deambular aquí",
    "Wandering": "Deambulando",
    "Wandering · staying put": "Deambulando · quieto",
    "You're offline": "No tienes conexión",
    "iOS doesn't let apps change the location of the phone they run on. Alibi plans the trip; a small computer on the USB cable (a Raspberry Pi Zero 2 W, or any computer) tells the iPhone where it is, using Apple's developer location tools.": "iOS no deja que una app cambie la ubicación del teléfono en el que se ejecuta. Alibi planea el recorrido; una pequeña computadora conectada al cable USB (una Raspberry Pi Zero 2 W, o cualquier computadora) le indica al iPhone dónde está, con las herramientas de ubicación para desarrolladores de Apple.",
}


def to_key(k: str) -> str:
    out = []
    i = 0
    while i < len(k):
        if k.startswith(BS + "(", i):
            depth = 1
            j = i + 2
            while depth:
                depth += {"(": 1, ")": -1}.get(k[j], 0)
                j += 1
            inner = k[i + 2 : j - 1]
            out.append("%lld" if inner.startswith("Int(") or inner == "number" else "%@")
            i = j
        else:
            out.append(k[i])
            i += 1
    return "".join(out)


def source_keys() -> set[str]:
    found = set()
    for f in glob.glob(str(SOURCES / "**" / "*.swift"), recursive=True):
        for m in PATTERN.finditer(Path(f).read_text(encoding="utf-8")):
            found.add(to_key(m.group(1)))
    return found


def main() -> int:
    keys = source_keys()
    missing = sorted(keys - set(ES) - UNTRANSLATED)
    unused = sorted(set(ES) - keys)
    if missing or unused:
        for k in missing:
            print(f"missing Spanish for: {k!r}")
        for k in unused:
            print(f"translation no longer used: {k!r}")
        return 1
    strings = {}
    for key in sorted(keys, key=str.lower):
        if key in UNTRANSLATED:
            strings[key] = {"shouldTranslate": False}
            continue
        strings[key] = {
            "localizations": {"es": {"stringUnit": {"state": "translated", "value": ES[key]}}}
        }
    catalog = {"sourceLanguage": "en", "strings": strings, "version": "1.0"}
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"wrote {len(strings)} strings to {OUT.relative_to(IOS.parent)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
