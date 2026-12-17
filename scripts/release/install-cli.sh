#!/usr/bin/env bash
# Links the annotate CLI from Annotate.app into the PATH.
#
#   install-cli.sh                    # links into /usr/local/bin, else ~/.local/bin
#   install-cli.sh --prefix DIR       # links into DIR
#   install-cli.sh --app PATH.app     # uses another copy of the app
#   install-cli.sh --uninstall        # removes the link
#
# The app ships this script in Annotate.app/Contents/Resources/install-cli.sh.
# A link (not a copy) keeps the CLI at the same version as the app.
set -euo pipefail

PREFIX=""
APP_PATH=""
UNINSTALL=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix) PREFIX="$2"; shift ;;
        --app) APP_PATH="$2"; shift ;;
        --uninstall) UNINSTALL=1 ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

if [[ -z "$APP_PATH" ]]; then
    HERE="$(cd "$(dirname "$0")" && pwd)"
    if [[ "$HERE" == *.app/Contents/Resources ]]; then
        APP_PATH="${HERE%/Contents/Resources}"
    elif [[ -d /Applications/Annotate.app ]]; then
        APP_PATH=/Applications/Annotate.app
    elif [[ -d "$HOME/Applications/Annotate.app" ]]; then
        APP_PATH="$HOME/Applications/Annotate.app"
    else
        echo "Cannot find Annotate.app. Pass --app PATH." >&2; exit 1
    fi
fi
CLI="$APP_PATH/Contents/Helpers/annotate"

if [[ -z "$PREFIX" ]]; then
    if [[ -d /usr/local/bin && -w /usr/local/bin ]]; then
        PREFIX=/usr/local/bin
    else
        PREFIX="$HOME/.local/bin"
    fi
fi
LINK="$PREFIX/annotate"

if [[ "$UNINSTALL" == 1 ]]; then
    if [[ -L "$LINK" ]]; then rm "$LINK"; echo "Removed $LINK"; else echo "No link at $LINK"; fi
    exit 0
fi

[[ -x "$CLI" ]] || { echo "No CLI at $CLI" >&2; exit 1; }
mkdir -p "$PREFIX"
if [[ -e "$LINK" && ! -L "$LINK" ]]; then
    echo "$LINK exists and is not a link. Remove it first." >&2; exit 1
fi
ln -sfn "$CLI" "$LINK"
echo "Linked $LINK -> $CLI"
case ":$PATH:" in
    *":$PREFIX:"*) ;;
    *) echo "Add $PREFIX to your PATH:  echo 'export PATH=\"$PREFIX:\$PATH\"' >> ~/.zshrc" ;;
esac
