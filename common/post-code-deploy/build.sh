#!/bin/bash
#
# Cloud Hook (common): post-code-update
#
# The post-code-update hook runs in response to code commits.
# When you push commits to a Git branch, the post-code-update hooks runs for
# each environment that is currently running that branch. See
# ../README.md for details.
#
# Usage: post-code-update site target-env source-branch deployed-tag repo-url
#                         repo-type

site="$1"
target_env="$2"

# Do not interfere with the RA environment
if [ "$target_env" == "ra" ]; then
  exit
fi

# You must set up the following variables in
# /mnt/gfs/home/$site/$target_env/nobackup/bashkeys.sh
#
# - `ACQUIACLI_KEY`
#    Cloud API Private key generated when you generate a token.
#    See: https://docs.acquia.com/cloud-platform/develop/api/auth/#cloud-generate-api-token
# - `ACQUIACLI_SECRET`
#    Cloud API secret generated when you generate a token.

# `AH_REALM` should be provided by the acquia environment
# see: https://docs.acquia.com/acquia-cloud/develop/env-variable/#available-environment-variables
if [ -z "$AH_REALM" ]
then
  echo "The REALM is not set."
  exit 1;
fi

# Environment you wish to get grab backups from. Examples: prod, test, dev, ra
ACQUIA_CANONICAL_ENV="prod"
# The name of the primary database you want to back up when pushing to the
# canonical environment. This is USUALLY the same as the site's name.
ACQUIA_DATABASE_NAME="$site"
# Max seconds to wait for the DB and files copies from the canonical env. A
# large DB copy can take well over ACLI_MAX_TIMEOUT's 600s default.
ACQUIA_COPY_TIMEOUT=3600

# A project can override these defaults in scripts/custom/hooks-config.sh.
# bashkeys.sh is sourced after it, so a value set there wins for that env.
HOOKS_CONFIG="$( dirname "$0" )/../../../scripts/custom/hooks-config.sh"
if [ -f "$HOOKS_CONFIG" ]; then
  source "$HOOKS_CONFIG"
fi

# Grab Keys
# @see https://docs.acquia.com/acquia-cloud-platform/manage-apps/files/system-files/private
source /mnt/gfs/home/$site/$target_env/nobackup/bashkeys.sh

if [ -z "$ACQUIACLI_KEY" ] || [ -z "$ACQUIACLI_SECRET" ]
then
  echo "There are no keys set up for this environment."
  exit 1;
fi

if [ -f "/mnt/gfs/home/$site/$target_env/nobackup/skipbuild" ]; then
  echo "The skip file was detected. You must run backups and build commands manually."
  exit 0;
fi
PROJECT_ROOT="$( dirname "$0" )/../../.."
pushd "$PROJECT_ROOT" || exit 1
acli_path="$(realpath ./vendor/bin/acli)"
acli="$acli_path -n"
HELPER_SCRIPT_PATH="$( dirname "$0" )/../../helper"

# Login to the Acquia API.
$acli auth:login -k "$ACQUIACLI_KEY" -s "$ACQUIACLI_SECRET"

# If we aren't on the cononical env, pull in cononical's db and files
if [ "$target_env" != "$ACQUIA_CANONICAL_ENV" ]; then
  FILES_PID=""

  # Each copy's task response is kept on shared storage, so a later hook run
  # (e.g. one whose previous run aborted mid-copy) waits on a copy that is
  # still going instead of starting a second one over it.
  TASK_DIR="/mnt/gfs/home/$site/$target_env/nobackup"
  DB_TASK_FILE="$TASK_DIR/db-copy-task.json"
  FILES_TASK_FILE="$TASK_DIR/files-copy-task.json"

  copy_in_progress() {
    local status
    status="$( ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/get-task-status.php" "$1" )"
    # An unreadable status means there is nothing to wait on.
    [ -n "$status" ] && [ "$status" != "completed" ] && [ "$status" != "failed" ]
  }

  if copy_in_progress "$DB_TASK_FILE"; then
    echo "A DB copy from $ACQUIA_CANONICAL_ENV to $target_env is already running. Waiting for it instead of starting another."
  else
    echo "Sync DB from $ACQUIA_CANONICAL_ENV to $target_env"
    $acli api:environments:database-copy "$site.$target_env" "$ACQUIA_DATABASE_NAME" "$site.$ACQUIA_CANONICAL_ENV" > "$DB_TASK_FILE"
  fi
  ACLI_MAX_TIMEOUT=$ACQUIA_COPY_TIMEOUT ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/wait-for-notification.php" "$DB_TASK_FILE" &
  DB_PID=$!
  echo "Job running as pid: $DB_PID"

  if copy_in_progress "$FILES_TASK_FILE"; then
    echo "A files copy from $ACQUIA_CANONICAL_ENV to $target_env is already running. Waiting for it instead of starting another."
    ACLI_MAX_TIMEOUT=$ACQUIA_COPY_TIMEOUT ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/wait-for-notification.php" "$FILES_TASK_FILE" &
    FILES_PID=$!
    echo "Job running as pid: $FILES_PID"
  else
    echo "Sync files from $ACQUIA_CANONICAL_ENV to $target_env"
    CANONICAL_UUID="$( ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/get-env-uuid.php" "$site.$ACQUIA_CANONICAL_ENV" )"
    if [ -z "$CANONICAL_UUID" ]; then
      echo "Couldn't sync over files because we couldn't get the canonical envs uuid."
    else
      $acli api:environments:file-copy "$site.$target_env" --source "$CANONICAL_UUID" > "$FILES_TASK_FILE"
      ACLI_MAX_TIMEOUT=$ACQUIA_COPY_TIMEOUT ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/wait-for-notification.php" "$FILES_TASK_FILE" &
      FILES_PID=$!
      echo "Job running as pid: $FILES_PID"
    fi
  fi

  # Building on a DB that is still being replaced runs updb/cim/deploy hooks
  # against tables that disappear mid-run, so stop instead.
  if ! wait "$DB_PID"; then
    echo "The DB copy from $ACQUIA_CANONICAL_ENV to $target_env did not complete. Aborting the build."
    exit 1
  fi
  # Missing files only break images, so a failed file copy doesn't stop the build.
  if [ -n "$FILES_PID" ] && ! wait "$FILES_PID"; then
    echo "The files copy from $ACQUIA_CANONICAL_ENV to $target_env did not complete. Continuing the build."
  fi
else
  # Backing up current environment.
  echo "Backup $target_env DB"
  TMP_FILE=$(mktemp --suffix=.json)
  $acli api:environments:database-backup-create "$site.$target_env" "$ACQUIA_DATABASE_NAME" > "$TMP_FILE"
  ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/wait-for-notification.php" "$TMP_FILE"
fi

popd || exit 1

echo "Starting Build for $target_env"

# Every environment builds like if it was production.

if [[ -f "$PROJECT_ROOT/scripts/custom/deploy.sh" ]]; then
echo "Running custom deployment script."
  "$PROJECT_ROOT/scripts/custom/deploy.sh" "$target_env"
else
  "$HELPER_SCRIPT_PATH/deploy.sh" "$target_env"
fi

pushd "$PROJECT_ROOT" || exit 1

echo "Finding domains that use Varnish."
DOMAINS="$( ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/get-env-domains.php" "$site.$target_env" )"
echo "Clearing Varnish cache for $DOMAINS"
# DOMAINS is an argument list. Purposfully not quoting it.
TMP_FILE=$(mktemp --suffix=.json)
$acli api:environments:clear-caches "$site.$target_env" $DOMAINS > "$TMP_FILE"
ACLI_MAX_TIMEOUT=60 ACLI_DELAY=5 ACLI_COMMAND="$acli" php "$HELPER_SCRIPT_PATH/wait-for-notification.php" "$TMP_FILE"

popd || exit 1

echo "Ending Build for $target_env"
