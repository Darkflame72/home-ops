#!/usr/bin/env bash
set -euo pipefail

chart="charts/network-policy"

helm lint --strict "$chart"

while IFS= read -r values; do
  release="$(basename "$(dirname "$values")")-network"
  echo "Rendering $values"
  helm lint --strict "$chart" --values "$values"
  helm template "$release" "$chart" --values "$values" >/dev/null
done < <(find apps -type f -name network.yaml -print | sort)
