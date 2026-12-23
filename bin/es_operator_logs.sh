#!/bin/bash
set -euo pipefail

kubectl -n elastic-system logs -f statefulset.apps/elastic-operator --all-containers=true
