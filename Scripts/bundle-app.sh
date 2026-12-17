#!/bin/bash
#
# Monta e assina build/app/MAC-LIMPO.app a partir do build do SwiftPM.
#
# O SwiftPM produz apenas um executável solto, mas um app de menu bar precisa de
# um bundle de verdade com LSUIElement — então o bundle é montado aqui em vez de
# manter um .xcodeproj versionado no repositório.
#
# Rode como seu usuário normal: a assinatura usa a identidade do login keychain,
# que o root não enxerga.

set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="MAC-LIMPO"
BUNDLE_ID="com.alexkads.${APP_NAME}"
CONFIGURATION="${CONFIGURATION:-release}"
BUILD_DIR=".build/${CONFIGURATION}"

# O bundle montado fica em build/app/, deliberadamente fora da raiz do repo: um
# .pkg instala em /Applications como root, e manter a cópia de desenvolvimento
# num caminho que nenhum instalador escreve evita builds futuros esbarrando em
# arquivos pertencentes ao root.
#
# Sobrescrevível: APP=build/Preview.app ./Scripts/bundle-app.sh
APP="${APP:-build/app/${APP_NAME}.app}"

# Fonte única de verdade da versão (SemVer). BUILD_NUMBER é o CFBundleVersion
# monotônico; sobrescreva ao cortar um build: BUILD_NUMBER=3 ./Scripts/bundle-app.sh
VERSION="$(tr -d ' \n' < VERSION 2>/dev/null || echo '1.3.7')"
BUILD_NUMBER="${BUILD_NUMBER:-23}"

if [ "$(id -u)" -eq 0 ]; then
    echo "error: rode como seu usuário normal, não com sudo." >&2
    echo "       a assinatura precisa da identidade do login keychain." >&2
    exit 1
fi

# ---------------------------------------------------------------- identidade

# Descoberta no keychain em vez de fixada no script, para que um clone compile
# na máquina de quem for. Developer ID vem primeiro porque é a única que pode
# ser notarizada; ad-hoc ("-") é o último recurso e mantém o comportamento
# histórico deste repositório.
#
# Sobrescreva com: IDENTITY="Developer ID Application: ..." ./Scripts/bundle-app.sh
if [ -z "${IDENTITY:-}" ]; then
    IDENTITY=$(
        security find-identity -v -p codesigning 2>/dev/null \
            | awk -F'"' '/Developer ID Application/ { print $2; exit }'
    )
fi
if [ -z "${IDENTITY:-}" ]; then
    IDENTITY=$(
        security find-identity -v -p codesigning 2>/dev/null \
            | awk -F'"' '/Apple Development/ { print $2; exit }'
    )
fi
if [ -z "${IDENTITY:-}" ]; then
    IDENTITY="-"
    echo "note: nenhuma identidade de assinatura no keychain — usando ad-hoc."
    echo "      um app ad-hoc instala e roda localmente, mas não pode ser notarizado."
fi

# ---------------------------------------------------------------- build

echo "==> Compilando ($CONFIGURATION)"
swift build -c "$CONFIGURATION" -Xswiftc -O --product "$APP_NAME"

if [ ! -f "$BUILD_DIR/$APP_NAME" ]; then
    echo "error: executável não encontrado em $BUILD_DIR/$APP_NAME" >&2
    exit 1
fi

# ---------------------------------------------------------------- bundle

echo "==> Montando $APP"

# Menciona a sobra da época em que o bundle era montado na raiz do repositório,
# mas nunca bloqueia por causa dela: nada mais lê aquele caminho, então é lixo
# antigo e não um erro que o usuário precise limpar antes de trabalhar.
LEGACY_APP="${APP_NAME}.app"
if [ -d "$LEGACY_APP" ]; then
    echo "note: ./$LEGACY_APP é sobra do bundling antigo e não é mais usado."
    echo "      remova quando for conveniente:  rm -rf $LEGACY_APP"
fi

if [ -d "$APP" ] && [ ! -w "$APP" ] 2>/dev/null; then
    echo "error: $APP não é gravável. remova com: sudo rm -rf $APP" >&2
    exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
chmod 755 "$APP/Contents/MacOS/$APP_NAME"

# O Info.plist é sempre reescrito a partir daqui — nunca copiado de um arquivo
# existente, que pode estar com versão velha.
cat > "$APP/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>pt-BR</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.6</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2025-2026 Alex S S Fonseca. Free software under GPL-3.0-or-later.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>MAC-LIMPO needs permission to execute shell commands for cleaning operations.</string>
</dict>
</plist>
EOF

echo "APPL????" > "$APP/Contents/PkgInfo"

# ---------------------------------------------------------------- ícone

if [ -d "Assets.xcassets" ]; then
    echo "==> Compilando ícone"
    xcrun actool Assets.xcassets \
        --compile "$APP/Contents/Resources" \
        --platform macosx \
        --minimum-deployment-target 26.6 \
        --app-icon AppIcon \
        --output-partial-info-plist /tmp/assetcatalog_generated_info.plist > /dev/null || \
        echo "warning: compilação do ícone reportou problemas (seguindo sem ícone customizado)."
else
    echo "warning: Assets.xcassets não encontrado — seguindo sem ícone customizado."
fi

# ---------------------------------------------------------------- App Intents

# Os App Intents (Atalhos, Spotlight, Siri, Apple Intelligence) só aparecem no
# sistema se o bundle levar Contents/Resources/Metadata.appintents. O Xcode o
# gera com o appintentsmetadataprocessor, a partir dos valores constantes que o
# compilador extrai dos tipos do App Intents (.swiftconstvalues). O `swift
# build` atual (Swift Build) já extrai esses valores, mas não roda o
# processador: rodamos aqui. Sem o Xcode completo (só as Command Line Tools,
# caso do install.sh) ou com um SwiftPM antigo, o app sai sem os atalhos.
INTENTS_DIR="$PWD/.build/appintents"
CONFIG_DIR="$(echo "$CONFIGURATION" | awk '{ print toupper(substr($0, 1, 1)) substr($0, 2) }')"  # release → Release
OBJECTS=$(find "$PWD/.build" -type d -path "*/$CONFIG_DIR/${APP_NAME}-p.build/Objects-normal/arm64" 2>/dev/null | head -1 || true)
if [ -n "$OBJECTS" ] && ls "$OBJECTS"/*.swiftconstvalues > /dev/null 2>&1 && [ -f "$OBJECTS/$APP_NAME.SwiftFileList" ] \
    && xcrun --find appintentsmetadataprocessor > /dev/null 2>&1; then
    echo "==> Gerando Metadata.appintents"
    rm -rf "$INTENTS_DIR"
    mkdir -p "$INTENTS_DIR"
    ls "$OBJECTS"/*.swiftconstvalues > "$INTENTS_DIR/constvalues.txt"
    TOOLCHAIN="$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")"
    XCODE_BUILD="$(xcodebuild -version 2>/dev/null | awk '/Build version/ { print $3 }')"
    xcrun appintentsmetadataprocessor \
        --output "$INTENTS_DIR/out" \
        --toolchain-dir "$TOOLCHAIN" \
        --module-name "$(echo "$APP_NAME" | tr '-' '_')" \
        --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
        --xcode-version "${XCODE_BUILD:-unknown}" \
        --platform-family macOS \
        --deployment-target 26.6 \
        --target-triple "arm64-apple-macos26.6" \
        --source-file-list "$OBJECTS/$APP_NAME.SwiftFileList" \
        --swift-const-vals-list "$INTENTS_DIR/constvalues.txt" \
        --binary-file "$APP/Contents/MacOS/$APP_NAME" \
        --force > "$INTENTS_DIR/processor.log" 2>&1 || {
        tail -20 "$INTENTS_DIR/processor.log" >&2
        echo "error: o appintentsmetadataprocessor falhou (log em $INTENTS_DIR/processor.log)." >&2
        exit 1
    }
    if [ ! -f "$INTENTS_DIR/out/Metadata.appintents/extract.actionsdata" ]; then
        echo "error: Metadata.appintents não foi gerado — os atalhos não apareceriam no sistema." >&2
        exit 1
    fi
    cp -R "$INTENTS_DIR/out/Metadata.appintents" "$APP/Contents/Resources/"
else
    echo "note: sem o Xcode completo, o app sai sem Metadata.appintents (Atalhos/Spotlight não veem os intents)."
fi

# ---------------------------------------------------------------- idiomas

# Inglês (base) e português do Brasil. Os catálogos viram en.lproj/ e
# pt-BR.lproj/ dentro de Resources; o app segue o idioma do macOS e cai no
# inglês para o que não tiver tradução. Textos novos: make strings.
echo "==> Compilando traduções"
# O xcstringstool vem com o Xcode; só com as Command Line Tools (caminho do
# install.sh) o mesmo resultado sai de Scripts/compile-xcstrings.py.
for catalog in Localization/*.xcstrings; do
    [ -f "$catalog" ] || continue
    if xcrun --find xcstringstool > /dev/null 2>&1; then
        xcrun xcstringstool compile "$catalog" --output-directory "$APP/Contents/Resources" > /dev/null
    else
        python3 Scripts/compile-xcstrings.py "$catalog" "$APP/Contents/Resources"
    fi
done

# ---------------------------------------------------------------- assinatura

echo "==> Assinando com: $IDENTITY"

# Quarentena precisa sair antes da assinatura: um xattr adicionado depois
# invalida o selo, e um adicionado antes vai junto para dentro do .pkg.
xattr -cr "$APP"

if [ "$IDENTITY" = "-" ]; then
    codesign --force --deep --sign - "$APP"
else
    codesign --force --options runtime --timestamp=none \
        --identifier "$BUNDLE_ID" \
        --sign "$IDENTITY" \
        "$APP"
fi

echo "==> Verificando assinatura"
codesign --verify --deep --strict "$APP" 2>/dev/null \
    || echo "warning: verificação reportou problemas (esperado para assinatura ad-hoc)."

TEAM=$(codesign -dv "$APP" 2>&1 | awk -F= '/TeamIdentifier/ {print $2}')

echo
echo "Built:  $APP  (v$VERSION build $BUILD_NUMBER)"
echo "Team:   ${TEAM:-<none>}"
echo
echo "Next:   make installer     # gera o .pkg"
echo "  ou:   make dmg           # gera o .dmg"
