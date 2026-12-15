#!/bin/bash
# Regenerates the README screenshots in docs/images from the sample schemas.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product DBGram
BIN="$(swift build --show-bin-path)/DBGram"
mkdir -p docs/images

shot() {  # shot <output> <schema> [ENV=value ...]
  local out=$1 schema=$2; shift 2
  env DBGRAM_SCREENSHOT="$PWD/docs/images/$out" "$@" "$BIN" "$schema" >/dev/null 2>&1
  echo "docs/images/$out"
}

shot overview-dark.png        samples/shop-postgres.schm DBGRAM_VIEW=main DBGRAM_APPEARANCE=dark  DBGRAM_SELECT_TABLE=shop.orders
shot relationship-light.png   samples/shop-postgres.schm DBGRAM_VIEW=main DBGRAM_APPEARANCE=light DBGRAM_SELECT_REF=shop.orders.customer_id
shot mongo-embeds-light.png   samples/shop-mongo.schm    DBGRAM_APPEARANCE=light DBGRAM_VIEW=Checkout DBGRAM_SELECT_TABLE=shop.orders
shot clickhouse-lineage.png   samples/analytics.schm     DBGRAM_APPEARANCE=light DBGRAM_VIEW=Events DBGRAM_SELECT_REF=events.page_views\>events.daily_views_mv
shot cross-db-light.png       samples/analytics.schm     DBGRAM_VIEW=main DBGRAM_APPEARANCE=light DBGRAM_SELECT_REF=app.orders.userId
