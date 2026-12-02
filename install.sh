# Re-running is safe; use --menu to also build and install the menu bar app.
MENU=0
for arg in "$@"; do
  case "$arg" in
    --menu) MENU=1 ;;
    -h|--help)
      echo "usage: ./install.sh [--menu]"
      exit 0 ;;
    *)
      echo "install: unknown option: $arg" >&2
      echo "usage: ./install.sh [--menu]" >&2
      exit 2 ;;
  esac
done

if [ "$MENU" = 1 ]; then
  echo "building the menu bar app"
  "$HERE/menu/build.sh"
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/HeatMenu.app"
  cp -R "$HERE/menu/HeatMenu.app" "$HOME/Applications/"
  echo "open ~/Applications/HeatMenu.app"
fi
