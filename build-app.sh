#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# Secrets.swift muss existieren (gitignored, generiert via make-secrets.sh)
SECRETS_FILE="$ROOT/Sources/simplebanking/Secrets.swift"
if [[ ! -f "$SECRETS_FILE" ]]; then
    echo ""
    echo "Fehler: Sources/simplebanking/Secrets.swift fehlt."
    echo "Einmalig generieren mit:"
    echo "  ./make-secrets.sh \"YAXI_KEY_ID\" \"YAXI_SECRET_BASE64\""
    echo ""
    exit 1
fi

# (seit 2026-05-22: Bank-Logos + Brand-Colors kommen aus dem gebundelten
#  YAXI-Catalog `Resources/yaxi-bank-catalog.json`. Kein `generate-bank-colors`-
#  Script-Aufruf mehr nötig.)

# App-Intents-Metadaten: Kurzbefehle und Spotlight finden die Intents nur über ein
# `Metadata.appintents`-Bundle in Contents/Resources. Erzeugt wird es unten von
# `appintentsmetadataprocessor`, der die Const-Value-Metadaten des Compilers braucht.
#
# Zwei Schalter sind nötig, und der zweite steht nirgends geschrieben: Ohne die Liste der
# Protokolle, nach denen gesammelt werden soll, bleibt `-emit-const-values-path` stumm.
# Xcode hält die Liste vor, aber in einem eigenen Format — das Frontend will ein flaches
# Array und lehnt die Originaldatei sonst als „malformed" ab.
INTENTS_WORK="$ROOT/.build/appintents"
INTENTS_CONSTVALS="$INTENTS_WORK/simplebanking.swiftconstvalues"
INTENTS_PROTOCOLS="$INTENTS_WORK/protocols.json"
TOOLCHAIN_DIR="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain"
INTENTS_PROCESSOR="$TOOLCHAIN_DIR/usr/bin/appintentsmetadataprocessor"
INTENTS_PROTOCOL_SRC="$TOOLCHAIN_DIR/usr/share/swift/SwiftConstantValues/AppIntents.json"

# Nicht leeren: Bei einem inkrementellen Bau läuft der Compiler nicht, und die
# Const-Values entstehen nicht neu. Ändert sich an den Intents etwas, wird das Modul
# ohnehin neu übersetzt und die Datei überschrieben.
mkdir -p "$INTENTS_WORK"
INTENTS_FLAGS=()
if [[ -x "$INTENTS_PROCESSOR" && -f "$INTENTS_PROTOCOL_SRC" ]]; then
    if python3 -c "
import json, sys
d = json.load(open('$INTENTS_PROTOCOL_SRC'))
json.dump(d['constValueProtocols'], open('$INTENTS_PROTOCOLS','w'))
" 2>/dev/null; then
        INTENTS_FLAGS=(
            -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file
            -Xswiftc -Xfrontend -Xswiftc "$INTENTS_PROTOCOLS"
            -Xswiftc -emit-const-values-path -Xswiftc "$INTENTS_CONSTVALS"
        )
    else
        echo "Warning: Protokoll-Liste für App Intents nicht lesbar — Kurzbefehle fehlen."
    fi
else
    echo "Warning: appintentsmetadataprocessor nicht gefunden (voller Xcode nötig) — Kurzbefehle fehlen."
fi

# Universal binary: separat bauen, dann mit lipo zusammenführen.
#
# `--product simplebanking` ist hier nicht kosmetisch: Ohne die Einschränkung baut SwiftPM
# alle Produkte in einem Rutsch, und weil `-Xswiftc` für jedes Modul gilt, schreiben CLI
# und MCP in dieselbe Const-Values-Datei. Wer zuletzt fertig wird, gewinnt — und das
# Metadaten-Bundle wäre mal vollständig, mal leer. CLI und MCP baut das Skript ohnehin
# weiter unten einzeln.
#
# Der REWE-Prüfstand war hier früher der dritte Mitschreiber; er ist seit dem 05.10.2026
# ein eigenes Paket (`scripts/REWEPoc/Package.swift`) und taucht gar nicht mehr auf.
swift build --build-system native -c release --arch arm64 --product simplebanking "${INTENTS_FLAGS[@]}"
swift build --build-system native -c release --arch x86_64 --product simplebanking

# Sofort prüfen: Sind es wirklich die Typen der App? Eine leere oder fremde Datei würde
# unten ein wohlgeformtes, aber leeres Metadaten-Bundle ergeben — in Kurzbefehlen wäre
# dann einfach nichts, ohne dass der Build etwas gemeldet hätte.
if [[ ${#INTENTS_FLAGS[@]} -gt 0 ]]; then
    if ! grep -q '"simplebanking\.' "$INTENTS_CONSTVALS" 2>/dev/null; then
        # Fehlt die Datei, war der Bau inkrementell fertig — dann hilft nur, das Modul
        # einmal zur Übersetzung zu zwingen. Kostet gut zwei Minuten, aber nur in diesem
        # Fall; der Normalfall ist der Bau, bei dem sich ohnehin etwas geändert hat.
        echo "Const-Values fehlen (inkrementeller Bau) — App-Modul wird einmal neu übersetzt."
        touch "$ROOT/Sources/simplebanking/BankingIntents.swift"
        swift build --build-system native -c release --arch arm64 --product simplebanking "${INTENTS_FLAGS[@]}"
    fi
    if ! grep -q '"simplebanking\.' "$INTENTS_CONSTVALS" 2>/dev/null; then
        echo "FATAL: Const-Values enthalten keine simplebanking-Typen — App Intents wären leer." >&2
        exit 1
    fi
fi

BIN_ARM64="$ROOT/.build/arm64-apple-macosx/release/simplebanking"
BIN_X86="$ROOT/.build/x86_64-apple-macosx/release/simplebanking"
BIN="$ROOT/.build/universal/simplebanking"

mkdir -p "$ROOT/.build/universal"
lipo -create -output "$BIN" "$BIN_ARM64" "$BIN_X86"
echo "Universal binary created: $(lipo -archs "$BIN")"

if [[ ! -x "$BIN" ]]; then
    echo "Error: universal binary not found at $BIN"
    exit 1
fi
OUTDIR="$ROOT/SimpleBankingBuild"
APP="$OUTDIR/simplebanking.app"
ICON_SRC="${ICON_SRC:-$ROOT/Resources/icon_full_black.png}"
VERSION_BASE="${VERSION_BASE:-2.5.1}"

mkdir -p "$OUTDIR"
rm -rf "$APP"

BUILD_NUMBER_FILE="$OUTDIR/.build-number"
PREVIOUS_BUILD="0"
if [[ -f "$BUILD_NUMBER_FILE" ]]; then
    PREVIOUS_BUILD="$(tr -d '[:space:]' < "$BUILD_NUMBER_FILE")"
fi
if [[ ! "$PREVIOUS_BUILD" =~ ^[0-9]+$ ]]; then
    PREVIOUS_BUILD="0"
fi

BUILD_SEQ="$((PREVIOUS_BUILD + 1))"
printf "%s\n" "$BUILD_SEQ" > "$BUILD_NUMBER_FILE"
BUILD_DATE="$(date '+%Y-%m-%d')"
BUILD_TIME="$(date '+%H:%M:%S')"
BUILD_TIMESTAMP="$BUILD_DATE $BUILD_TIME"
# CFBundleVersion: konkateniertes YYYYMMDD-SEQ als single-Integer.
# Hintergrund: Sparkles SUStandardVersionComparator vergleicht <sparkle:version>
# component-weise (split auf '.' '_' '-'). Bestands-User mit alten Date-Format-Builds
# (z.B. CFBundleVersion „20260417_045814_93" für 1.3.8) hätten bei plain-int CFBundle-
# Version (z.B. „161") component-weise: 20260417 > 161 → User wird als „up to date"
# eingestuft trotz neuem Release. Daher CFBundleVersion ≥ alte Date-Format-Builds:
# „20260502161" (11 Zeichen, single int, < 18-Char-Limit, keine führenden Nullen,
# Apple-/Amore-/MDM-konform). Monotonie: YYYYMMDD steigt, SEQ steigt innerhalb des
# Tages.
BUILD_DATE_NODASH="$(date '+%Y%m%d')"
BUILD_NUMBER="${BUILD_DATE_NODASH}${BUILD_SEQ}"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

# Compile Metal shaders → default.metallib (fallback to precompiled if toolchain unavailable)
METAL_SRC_DIR="$ROOT/Sources/simplebanking"
METAL_WORK="$ROOT/.build/metal-work"
METALLIB_DEST="$APP/Contents/Resources/default.metallib"
METALLIB_PRECOMPILED="$ROOT/Resources/precompiled/default.metallib"
rm -rf "$METAL_WORK" && mkdir -p "$METAL_WORK"
METAL_AIR_FILES=()
while IFS= read -r -d '' mf; do
    air="$METAL_WORK/$(basename "${mf%.metal}.air")"
    xcrun -sdk macosx metal -c "$mf" -o "$air" 2>/dev/null && METAL_AIR_FILES+=("$air")
done < <(find "$METAL_SRC_DIR" -name "*.metal" -print0)
if [[ ${#METAL_AIR_FILES[@]} -gt 0 ]]; then
    xcrun -sdk macosx metallib "${METAL_AIR_FILES[@]}" -o "$METALLIB_DEST"
    echo "Metal shaders compiled → default.metallib"
elif [[ -f "$METALLIB_PRECOMPILED" ]]; then
    cp "$METALLIB_PRECOMPILED" "$METALLIB_DEST"
    echo "Metal shaders copied from precompiled → default.metallib"
else
    echo "Warning: no Metal shaders available — ripple effect will not work"
fi

# Read Sparkle config (generated once via setup-sparkle.sh)
SPARKLE_PUBLIC_KEY=""
SPARKLE_FEED_URL=""
if [[ -f "$ROOT/sparkle-public-key.txt" ]]; then
    SPARKLE_PUBLIC_KEY="$(tr -d '[:space:]' < "$ROOT/sparkle-public-key.txt")"
fi
if [[ -f "$ROOT/sparkle-feed-url.txt" ]]; then
    SPARKLE_FEED_URL="$(tr -d '[:space:]' < "$ROOT/sparkle-feed-url.txt")"
fi

CATEGORIES_JSON_SRC="$ROOT/Sources/simplebanking/Resources/categories_de.json"
CLIPPY_PNG_SRC="$ROOT/Sources/simplebanking/Resources/Clippy.png"
CLIPPY_ANIMATIONS_SRC="$ROOT/Sources/simplebanking/Resources/animations.json"
if [[ -f "$CATEGORIES_JSON_SRC" ]]; then
    cp "$CATEGORIES_JSON_SRC" "$APP/Contents/Resources/categories_de.json"
fi
if [[ -f "$CLIPPY_PNG_SRC" ]]; then
    cp "$CLIPPY_PNG_SRC" "$APP/Contents/Resources/Clippy.png"
fi
if [[ -f "$CLIPPY_ANIMATIONS_SRC" ]]; then
    cp "$CLIPPY_ANIMATIONS_SRC" "$APP/Contents/Resources/animations.json"
fi
BANK_LOGOS_SRC="$ROOT/Sources/simplebanking/Resources/bank-logos"
if [[ -d "$BANK_LOGOS_SRC" ]]; then
    cp -R "$BANK_LOGOS_SRC" "$APP/Contents/Resources/bank-logos"
fi
MERCHANT_LOGOS_SRC="$ROOT/Sources/simplebanking/Resources/merchant-logos"
if [[ -d "$MERCHANT_LOGOS_SRC" ]]; then
    cp -R "$MERCHANT_LOGOS_SRC" "$APP/Contents/Resources/merchant-logos"
fi

# Schriften flach nach Contents/Resources/ — sie werden über Bundle.main geladen
# (ThemeFonts.registerBundledFonts, MonthlyReportPDFRenderer). Der SwiftPM-
# Bundle.module-Accessor ist im handgebauten .app nicht verlässlich, siehe
# Bank-Katalog weiter unten. VT323 trägt das BTX-Theme, SpaceMono den PDF-Report.
FONTS_SRC="$ROOT/Sources/simplebanking/Resources/Fonts"
if [[ -d "$FONTS_SRC" ]]; then
    cp "$FONTS_SRC"/*.ttf "$APP/Contents/Resources/" 2>/dev/null || true
    # OFL-1.1 verlangt, dass der Lizenztext mit der Schrift ausgeliefert wird.
    cp "$FONTS_SRC"/*OFL.txt "$APP/Contents/Resources/" 2>/dev/null || true
    echo "Fonts bundled: $(ls "$FONTS_SRC"/*.ttf | xargs -n1 basename | tr '\n' ' ')"
fi

# YAXI-Bank-Katalog. MUSS nach Contents/Resources/ — BankLogoCatalog/BankLogoCache
# laden ihn über BankCatalogResource (Bundle.main). Liegt er nicht im .app, bleibt
# der Bank-Logo-Katalog leer (Logos fehlen). Früher (1.6.0) wurde er über den
# SwiftPM-`Bundle.module`-Accessor gelesen, der hier mit fatalError (EXC_BREAKPOINT)
# crashte, weil das generierte simplebanking_simplebanking.bundle im handgebauten
# .app nicht an der erwarteten Stelle liegt — jeder User MIT konfigurierter Bank
# stürzte beim Start ab. Jetzt blanke Datei am Standard-Ort, signier-/notar-sicher.
CATALOG_JSON_SRC="$ROOT/Sources/simplebanking/Resources/yaxi-bank-catalog.json"
if [[ -f "$CATALOG_JSON_SRC" ]]; then
    cp "$CATALOG_JSON_SRC" "$APP/Contents/Resources/yaxi-bank-catalog.json"
    echo "Bank catalog bundled: yaxi-bank-catalog.json"
else
    echo "FATAL: bank catalog not found at $CATALOG_JSON_SRC" >&2
    exit 1
fi

# Generate .icns from source PNG if available
if [[ -f "$ICON_SRC" ]]; then
    ICONSET="$ROOT/.build/AppIcon.iconset"
    rm -rf "$ICONSET"
    mkdir -p "$ICONSET"
    
    # Generate all required sizes
    sips -z 16 16     "$ICON_SRC" --out "$ICONSET/icon_16x16.png" >/dev/null 2>&1
    sips -z 32 32     "$ICON_SRC" --out "$ICONSET/icon_16x16@2x.png" >/dev/null 2>&1
    sips -z 32 32     "$ICON_SRC" --out "$ICONSET/icon_32x32.png" >/dev/null 2>&1
    sips -z 64 64     "$ICON_SRC" --out "$ICONSET/icon_32x32@2x.png" >/dev/null 2>&1
    sips -z 128 128   "$ICON_SRC" --out "$ICONSET/icon_128x128.png" >/dev/null 2>&1
    sips -z 256 256   "$ICON_SRC" --out "$ICONSET/icon_128x128@2x.png" >/dev/null 2>&1
    sips -z 256 256   "$ICON_SRC" --out "$ICONSET/icon_256x256.png" >/dev/null 2>&1
    sips -z 512 512   "$ICON_SRC" --out "$ICONSET/icon_256x256@2x.png" >/dev/null 2>&1
    sips -z 512 512   "$ICON_SRC" --out "$ICONSET/icon_512x512.png" >/dev/null 2>&1
    sips -z 1024 1024 "$ICON_SRC" --out "$ICONSET/icon_512x512@2x.png" >/dev/null 2>&1
    
    # Convert to .icns
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
    rm -rf "$ICONSET"
    
    # CFBundleIconFile (legacy): Finder/Dock zeigen das .icns aus Resources/.
    # CFBundleIconName (post-macOS-11): NSImage(named: "AppIcon") findet das Icon
    # ohne Asset-Catalog. Beide setzen — Finder und SwiftUI gehen auf
    # unterschiedliche Lookup-Pfade.
    ICON_KEY='<key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>'
    echo "Icon created from $ICON_SRC"
else
    ICON_KEY=""
    echo "Warning: Icon source not found at $ICON_SRC"
fi

# Routex-SDK-Version aus Package.resolved für die Diagnose-Ansicht extrahieren.
# Fällt zurück auf "?" falls Datei nicht da oder Format unerwartet.
ROUTEX_VERSION="?"
ROUTEX_REVISION="?"
if [[ -f "$ROOT/Package.resolved" ]]; then
    ROUTEX_VERSION=$(awk '/"identity" : "routex-client-swift"/ { found=1 } found && /"version"/ { gsub(/[",]/, "", $3); print $3; exit }' "$ROOT/Package.resolved" 2>/dev/null || echo "?")
    ROUTEX_REVISION=$(awk '/"identity" : "routex-client-swift"/ { found=1 } found && /"revision"/ { gsub(/[",]/, "", $3); print $3; exit }' "$ROOT/Package.resolved" 2>/dev/null | cut -c1-7 || echo "?")
    [[ -z "$ROUTEX_VERSION" ]] && ROUTEX_VERSION="?"
    [[ -z "$ROUTEX_REVISION" ]] && ROUTEX_REVISION="?"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>simplebanking</string>
  <key>CFBundleExecutable</key><string>simplebanking</string>
  <key>CFBundleIdentifier</key><string>tech.yaxi.simplebanking</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>simplebanking</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION_BASE}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>SBBuildDate</key><string>${BUILD_DATE}</string>
  <key>SBBuildTime</key><string>${BUILD_TIME}</string>
  <key>SBBuildTimestamp</key><string>${BUILD_TIMESTAMP}</string>
  <key>SBRoutexVersion</key><string>${ROUTEX_VERSION}</string>
  <key>SBRoutexRevision</key><string>${ROUTEX_REVISION}</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>SUFeedURL</key><string>${SPARKLE_FEED_URL}</string>
  <key>SUPublicEDKey</key><string>${SPARKLE_PUBLIC_KEY}</string>
  <!-- Ohne diesen Schlüssel fragt Sparkle beim ersten Start, ob es automatisch
       nachsehen darf. Die Frage hat sich erledigt, seit die Prüfung nichts mehr
       aufpoppen lässt: Sie färbt nur ein Zeichen in der Leiste ein und legt ein
       Band ins Flyout (gentle reminders, siehe UpdateChecker). Vorher erfuhr nur
       von einer neuen Fassung, wer von sich aus ins Menü sah — deshalb lief
       draußen noch 2.0.7, als 2.0.9 seit zwei Wochen bereitlag. -->
  <key>SUEnableAutomaticChecks</key><true/>
  <key>NSRemindersUsageDescription</key><string>simplebanking erstellt Erinnerungen für Buchungen in der Reminders-App.</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>tech.yaxi.simplebanking.auth</string>
      <key>CFBundleURLSchemes</key><array><string>simplebanking</string></array>
    </dict>
  </array>
  <key>NSRemindersFullAccessUsageDescription</key><string>simplebanking erstellt Erinnerungen für Buchungen in der Reminders-App.</string>
  $ICON_KEY
</dict>
</plist>
PLIST

cp "$BIN" "$APP/Contents/MacOS/simplebanking"

# Build simplebanking-mcp (MCP server — no AppKit, no GRDB)
swift build --build-system native -c release --arch arm64 --product simplebanking-mcp
swift build --build-system native -c release --arch x86_64 --product simplebanking-mcp
MCP_ARM64="$ROOT/.build/arm64-apple-macosx/release/simplebanking-mcp"
MCP_X86="$ROOT/.build/x86_64-apple-macosx/release/simplebanking-mcp"
MCP_UNIVERSAL="$ROOT/.build/universal/simplebanking-mcp"
lipo -create -output "$MCP_UNIVERSAL" "$MCP_ARM64" "$MCP_X86"
cp "$MCP_UNIVERSAL" "$APP/Contents/MacOS/simplebanking-mcp"
echo "MCP server bundled: $(lipo -archs "$MCP_UNIVERSAL")"

# Build simplebanking-cli (Terminal CLI — liest DB/UserDefaults direkt)
swift build --build-system native -c release --arch arm64 --product simplebanking-cli
swift build --build-system native -c release --arch x86_64 --product simplebanking-cli
CLI_ARM64="$ROOT/.build/arm64-apple-macosx/release/simplebanking-cli"
CLI_X86="$ROOT/.build/x86_64-apple-macosx/release/simplebanking-cli"
CLI_UNIVERSAL="$ROOT/.build/universal/simplebanking-cli"
lipo -create -output "$CLI_UNIVERSAL" "$CLI_ARM64" "$CLI_X86"
cp "$CLI_UNIVERSAL" "$APP/Contents/MacOS/simplebanking-cli"
echo "CLI bundled: $(lipo -archs "$CLI_UNIVERSAL")"

# Build simplebanking-mmimport (liest die MoneyMoney-Datenbank, SQLCipher)
#
# Eigenes Programm und nicht Teil der App, weil es nicht geht: SQLCipher
# definiert 292 `sqlite3_*`-Symbole, von denen GRDB 82 aus
# /usr/lib/libsqlite3.dylib bezieht. Der Versuch scheitert schon vor dem Linker,
# weil swift-sqlcipher ein GRDB-taugliches `grdb.h` mitbringt, das mit GRDBs
# eigenem `CSQLite/shim.h` kollidiert (`redefinition of
# '_enableDoubleQuotedStringLiterals'`). Gemessen am 11.11.2026, nicht vermutet.
#
# `MoneyMoneyLesepfad.helfer` sucht ihn neben `Bundle.main.executableURL` —
# fehlt er hier, findet die App im gebauten Bundle nichts und der Import
# scheitert mit „Helfer nicht gefunden", nicht mit einem Baufehler.
swift build --build-system native -c release --arch arm64 --product simplebanking-mmimport
swift build --build-system native -c release --arch x86_64 --product simplebanking-mmimport
MM_ARM64="$ROOT/.build/arm64-apple-macosx/release/simplebanking-mmimport"
MM_X86="$ROOT/.build/x86_64-apple-macosx/release/simplebanking-mmimport"
MM_UNIVERSAL="$ROOT/.build/universal/simplebanking-mmimport"
lipo -create -output "$MM_UNIVERSAL" "$MM_ARM64" "$MM_X86"
cp "$MM_UNIVERSAL" "$APP/Contents/MacOS/simplebanking-mmimport"
echo "MoneyMoney-Helfer bundled: $(lipo -archs "$MM_UNIVERSAL")"

# Kontostand-Widget (WidgetKit) als .appex in Contents/PlugIns. Der Einstiegspunkt
# `_NSExtensionMain` steht in Package.swift; ohne ihn stürzt das Widget beim Start ab.
# Die Kontoauswahl ist ein App Intent: wie bei der App eigene Const-Values, eigene Datei.
WIDGET_CONSTVALS="$INTENTS_WORK/simplebanking-widget.swiftconstvalues"
WIDGET_INTENTS_FLAGS=()
if [[ ${#INTENTS_FLAGS[@]} -gt 0 ]]; then
    WIDGET_INTENTS_FLAGS=(
        -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file
        -Xswiftc -Xfrontend -Xswiftc "$INTENTS_PROTOCOLS"
        -Xswiftc -emit-const-values-path -Xswiftc "$WIDGET_CONSTVALS"
    )
    # Inkrementell entstünde die Datei nicht neu (siehe oben bei der App).
    rm -f "$WIDGET_CONSTVALS"
    touch "$ROOT/Sources/simplebanking-widget/KontostandWidget.swift"
fi
swift build --build-system native -c release --arch arm64 --product simplebanking-widget "${WIDGET_INTENTS_FLAGS[@]+"${WIDGET_INTENTS_FLAGS[@]}"}"
swift build --build-system native -c release --arch x86_64 --product simplebanking-widget
WIDGET_UNIVERSAL="$ROOT/.build/universal/simplebanking-widget"
lipo -create -output "$WIDGET_UNIVERSAL" \
    "$ROOT/.build/arm64-apple-macosx/release/simplebanking-widget" \
    "$ROOT/.build/x86_64-apple-macosx/release/simplebanking-widget"
APPEX="$APP/Contents/PlugIns/simplebanking-widget.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp "$WIDGET_UNIVERSAL" "$APPEX/Contents/MacOS/simplebanking-widget"
cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>de</string>
  <key>CFBundleDisplayName</key><string>simplebanking</string>
  <key>CFBundleExecutable</key><string>simplebanking-widget</string>
  <key>CFBundleIdentifier</key><string>tech.yaxi.simplebanking.widget</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>simplebanking-widget</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>${VERSION_BASE}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
  </dict>
</dict>
</plist>
PLIST
if [[ ${#WIDGET_INTENTS_FLAGS[@]} -gt 0 ]]; then
    find "$ROOT/Sources/simplebanking-widget" -name "*.swift" > "$INTENTS_WORK/widget-sources.txt"
    printf "%s\n" "$WIDGET_CONSTVALS" > "$INTENTS_WORK/widget-constvals.txt"
    "$INTENTS_PROCESSOR" \
        --output "$APPEX/Contents/Resources" \
        --toolchain-dir "$TOOLCHAIN_DIR" \
        --module-name simplebanking_widget \
        --sdk-root "$(xcrun --show-sdk-path)" \
        --xcode-version "$(xcodebuild -version 2>/dev/null | awk '/Build version/ { print $3 }')" \
        --platform-family macOS \
        --deployment-target 14.0 \
        --target-triple arm64-apple-macos14.0 \
        --source-file-list "$INTENTS_WORK/widget-sources.txt" \
        --swift-const-vals-list "$INTENTS_WORK/widget-constvals.txt" \
        --force >/dev/null 2>&1
    # Ohne die Metadaten bietet macOS beim Bearbeiten des Widgets keine Kontoauswahl an.
    if [[ ! -f "$APPEX/Contents/Resources/Metadata.appintents/extract.actionsdata" ]]; then
        echo "FATAL: Metadata.appintents für das Widget wurde nicht erzeugt." >&2
        exit 1
    fi
fi
echo "Widget bundled: $(lipo -archs "$WIDGET_UNIVERSAL")"

# Embed Sparkle.framework
#
# Die Suche lief früher per `find … | head -1` über eine UNGEORDNETE Menge, in der
# auch zwei Debug-Kopien liegen (.build/out/Products/Debug, .build/*/debug) — welche
# davon im DMG landet, war Zufall. Und der Rückfallzweig schloss mit `grep -v artifacts`
# ausgerechnet die kanonische Scheibe aus. Deshalb jetzt eine feste Reihenfolge, und
# **Abbruch**, wenn keine Release-Kopie da ist: Ein Release ohne Sparkle kann nicht
# aktualisieren, und das fällt erst beim Kunden auf.
SPARKLE_XC="$ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
SPARKLE_FW_SRC=""
for cand in "$SPARKLE_XC" \
            "$ROOT/.build/apple/Products/Release/Sparkle.framework" \
            "$ROOT/.build/arm64-apple-macosx/release/Sparkle.framework"; do
    if [[ -d "$cand" ]]; then SPARKLE_FW_SRC="$cand"; break; fi
done
if [[ -z "$SPARKLE_FW_SRC" ]]; then
    echo "FEHLER: keine Release-Kopie von Sparkle.framework gefunden." >&2
    echo "        'swift package resolve' holt sie; ohne sie kann die App nicht aktualisieren." >&2
    exit 1
fi
rm -rf "$APP/Contents/Frameworks/Sparkle.framework"
cp -R "$SPARKLE_FW_SRC" "$APP/Contents/Frameworks/Sparkle.framework"
# Add rpath so the binary finds Sparkle.framework at runtime inside the bundle
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/simplebanking" 2>/dev/null || true
echo "Embedded Sparkle.framework from $SPARKLE_FW_SRC"
echo "  Architekturen: $(lipo -archs "$APP/Contents/Frameworks/Sparkle.framework/Sparkle" 2>/dev/null || echo unbekannt)"

# App-Intents-Metadaten ins Bundle. Muss vor dem Signieren passieren — die Signatur
# versiegelt Contents/Resources, ein späteres Nachlegen bräche sie.
if [[ ${#INTENTS_FLAGS[@]} -gt 0 ]]; then
    find "$ROOT/Sources/simplebanking" -name "*.swift" > "$INTENTS_WORK/sources.txt"
    printf "%s\n" "$INTENTS_CONSTVALS" > "$INTENTS_WORK/constvals.txt"
    XCODE_BUILD_VERSION="$(xcodebuild -version 2>/dev/null | awk '/Build version/ { print $3 }')"
    "$INTENTS_PROCESSOR" \
        --output "$APP/Contents/Resources" \
        --toolchain-dir "$TOOLCHAIN_DIR" \
        --module-name simplebanking \
        --sdk-root "$(xcrun --show-sdk-path)" \
        --xcode-version "${XCODE_BUILD_VERSION:-unknown}" \
        --platform-family macOS \
        --deployment-target 14.0 \
        --target-triple arm64-apple-macos14.0 \
        --source-file-list "$INTENTS_WORK/sources.txt" \
        --swift-const-vals-list "$INTENTS_WORK/constvals.txt" \
        --force >/dev/null 2>&1
    if [[ -f "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" ]]; then
        AKTIONEN="$(python3 -c "
import json
print(len(json.load(open('$APP/Contents/Resources/Metadata.appintents/extract.actionsdata'))['actions']))
" 2>/dev/null || echo "?")"
        echo "App Intents bundled: ${AKTIONEN} Aktionen (Kurzbefehle, Spotlight)"
    else
        echo "FATAL: Metadata.appintents wurde nicht erzeugt." >&2
        exit 1
    fi
fi

# Signieren für Entwicklungsbauten (die App selbst ohne Sandbox).
#
# Mit Developer ID, wenn das Zertifikat da ist: Ad hoc signiert verweigert macOS den
# gemeinsamen Ordner mit dem Kontostand-Widget (EPERM, gemessen am 15.12.2026), das
# Widget bliebe leer. Ohne Zertifikat (fremder Rechner) bleibt es bei ad hoc.
# Überschreibbar mit DEV_SIGN_IDENTITY=- bzw. einer anderen Identität.
DEV_ENTITLEMENTS="$ROOT/Sources/simplebanking/simplebanking-dev.entitlements"
WIDGET_ENTITLEMENTS="$ROOT/Sources/simplebanking-widget/simplebanking-widget.entitlements"
DEV_SIGN="${DEV_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/Developer ID Application: .*\(FTJLR8JRNS\)/ { print $2; exit }')}"
if [[ -z "$DEV_SIGN" || "$DEV_SIGN" == "-" ]]; then
    DEV_SIGN="-"
    echo "Hinweis: ad hoc signiert, das Kontostand-Widget bleibt in diesem Bau leer."
fi
codesign --force --deep --sign "$DEV_SIGN" --entitlements "$DEV_ENTITLEMENTS" "$APP"
# `--deep` hat dem Widget die Entitlements der App gegeben. Es braucht seine eigenen
# (Sandbox), danach die App ohne `--deep` neu versiegeln.
codesign --force --sign "$DEV_SIGN" --entitlements "$WIDGET_ENTITLEMENTS" "$APPEX"
codesign --force --sign "$DEV_SIGN" --entitlements "$DEV_ENTITLEMENTS" "$APP"

echo "Built app: $APP"
echo "Version: ${VERSION_BASE} (Build ${BUILD_NUMBER})"
echo "Built at: ${BUILD_TIMESTAMP}"
