#!/bin/bash
# Download the latest version of the MatrixStore to the directory given by the
# MATRIXSTORE_BUILD_DIR setting for the active Django settings module.
#
# Usage:
# scripts/download_matrixstore.sh SSH_HOST REMOTE_SOURCE_DIR
#
# shfmt --indent 4 --write scripts/download_matrixstore.sh

set -euo pipefail

get_setting() {
    uv run openprescribing/manage.py shell --verbosity 0 --command "from django.conf import settings; print(settings.$1)" --settings "$DJANGO_SETTINGS_MODULE"
}

host=$1
source_dir=$2
target_dir=$(get_setting MATRIXSTORE_BUILD_DIR)

mkdir -p "$target_dir"

# matrixstore_live.sqlite is a symlink to the latest version of the MatrixStore. To
# preserve the behaviour of the matrixstore_set_live management command, we scp the
# symlink target (source_file) not the symlink itself (live_path).
printf -v live_path '%q' "${source_dir%/}/matrixstore_live.sqlite"
source_file=$(ssh "$host" "readlink -- $live_path")
# resolve a relative symlink
if [[ $source_file != /* ]]; then
    source_file="${source_dir%/}/$source_file"
fi

# If the latest version of the MatrixStore exists, then don't download it again.
target_file="$target_dir/${source_file##*/}"
if [[ -f $target_file ]]; then
    printf 'Skipping download because %s already exists.\n' "$target_file" >&2
    exit 0
fi

temp_file=$(mktemp "$target_dir/.matrixstore.XXXXXXXX")
# If a signal handler only removed the temporary file, Bash could resume and try
# to move the deleted file. Exit with a failure on signals so the script stops
# and the EXIT trap handles cleanup on both success and failure.
trap 'rm -f -- "$temp_file"' EXIT
trap 'exit 1' HUP INT TERM

scp "$host:$source_file" "$temp_file"
mv -f -- "$temp_file" "$target_file"
