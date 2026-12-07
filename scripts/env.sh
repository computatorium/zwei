while IFS='=' read -r k v; do
  case $k in ZWEI_*) eval "[ -n \"\${$k:-}\" ] || $k=\$v"; export "$k" ;; esac
done < "$root/release.env"
ZWEI_SITE_URL=${ZWEI_SITE_URL%/}
[ -z "$ZWEI_SITE_URL" ] || : "${ZWEI_UPDATE_URL:=$ZWEI_SITE_URL/latest.json}"
export ZWEI_SITE_URL
if [ -n "${ZWEI_UPDATE_URL:-}" ]; then export ZWEI_UPDATE_URL; else unset ZWEI_UPDATE_URL; fi
