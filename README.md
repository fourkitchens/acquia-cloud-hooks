# Acquia Cloud Hooks

Automated deployment hooks for Acquia Cloud Platform. These hooks run in response to code deployments and commits, handling Drupal deployment steps and Varnish cache clearing. The `post-code-deploy` hook also handles database/file synchronization.

## How It Works

Acquia Cloud Hooks are shell scripts that Acquia automatically executes when certain events occur in your environment. This package provides two hooks with different responsibilities:

| Hook | Trigger | Script |
|---|---|---|
| `post-code-deploy` | A tag or branch is deployed to an environment | `common/post-code-deploy/build.sh` |
| `post-code-update` | A commit is pushed to a branch currently deployed to an environment | `common/post-code-update/build.sh` |

## What Each Hook Does

Both hooks share these steps:

1. **Skip the RA environment** — the Release Agent environment is always bypassed.
2. **Check for a `skipbuild` file** — if present, exits immediately (see below).
3. **Authenticate** with the Acquia Cloud API via ACLI.
4. **Run deployment commands** via `helper/deploy.sh` (or a custom script if one exists).
5. **Clear Varnish caches** for all active domains in the environment.

### post-code-deploy only

In addition to the shared steps, `post-code-deploy` also **syncs data** from the canonical environment (default: `prod`):

- On non-canonical environments: copies the database and files from `prod` (runs concurrently).
  - The build waits for both copies. If the database copy fails or doesn't finish within `ACQUIA_COPY_TIMEOUT`, the hook stops before running any deploy commands. A failed files copy is reported and the build continues.
  - Each copy's task is saved in `/mnt/gfs/home/{site}/{environment}/nobackup/` (`db-copy-task.json`, `files-copy-task.json`). If a copy from an earlier hook run is still in progress, the hook waits for it instead of starting another.
- On the canonical environment: creates a database backup before deploying.

### post-code-update data sync (opt-in)

By default `post-code-update` doesn't sync data, so pushes keep each environment's database and files. To copy them from the canonical environment on every push as well, set `ACQUIA_COPY_ON_CODE_UPDATE=true` (see [Configuration Variables](#3-configuration-variables)). `post-code-update` then runs `common/post-code-deploy/build.sh` instead of its own steps.

### Default Deploy Script

`helper/deploy.sh` runs the standard Drupal deployment sequence:

```
drush updatedb
drush cache-rebuild
drush config-import
drush config-import  (second pass)
drush cache-rebuild
```

### Custom Deploy Script

To override the default deploy steps, create `scripts/custom/deploy.sh` in your project root. If this file exists, it will be called instead of `helper/deploy.sh`.

## Setup

### 1. Install via Composer

```bash
composer require fourkitchens/acquia-cloud-hooks
```

### 2. Configure API Credentials

For each environment, create a `bashkeys.sh` file at the private file path:

```
/mnt/gfs/home/{site}/{environment}/nobackup/bashkeys.sh
```

The file must export your Acquia Cloud API credentials:

```bash
export ACQUIACLI_KEY="your-api-key"
export ACQUIACLI_SECRET="your-api-secret"
```

Generate API tokens at: https://docs.acquia.com/cloud-platform/develop/api/auth/#cloud-generate-api-token

### 3. Configuration Variables

**`common/post-code-deploy/build.sh`** (data sync variables):

| Variable | Default | Description |
|---|---|---|
| `ACQUIA_CANONICAL_ENV` | `prod` | Environment to sync database and files from |
| `ACQUIA_DATABASE_NAME` | `$site` | Database name to backup/copy |
| `ACQUIA_COPY_TIMEOUT` | `3600` | Max seconds to wait for the database and files copies |
| `ACLI_MAX_TIMEOUT` | `600` | Max seconds to wait for other async API operations |
| `ACLI_DELAY` | `15` | Seconds between API status checks |

**`common/post-code-update/build.sh`**:

| Variable | Default | Description |
|---|---|---|
| `ACQUIA_COPY_ON_CODE_UPDATE` | `false` | Set to `true` to sync data on every push by running `post-code-deploy` |

Override these defaults in either place. Both are plain bash files that the hooks source:

1. **`scripts/custom/hooks-config.sh`** in your project root. It's committed, so the setting is reviewed and ships with the code. The hook passes the environment name as `$target_env`, so you can set per-environment values:
   ```bash
   ACQUIA_COPY_ON_CODE_UPDATE=true
   if [ "$target_env" == "prod" ]; then
     ACQUIA_COPY_ON_CODE_UPDATE=false
   fi
   ```
2. **`bashkeys.sh`** on the environment. It's sourced after `hooks-config.sh`, so a value set there wins for that environment.

## Skipping a Build

To disable automated deployment for a specific environment without removing the hook, create an empty file at:

```
/mnt/gfs/home/{site}/{environment}/nobackup/skipbuild
```

**Example:**
```bash
touch /mnt/gfs/home/mysite/dev/nobackup/skipbuild
```

When this file is detected, the hook exits immediately with a message:

```
The skip file was detected. You must run backups and build commands manually.
```

All automated steps are skipped — no database sync, no file sync, no Drush commands, no Varnish clearing. The hook exits with code `0` so the deployment itself still succeeds.

To re-enable automated builds, delete the file:

```bash
rm /mnt/gfs/home/mysite/dev/nobackup/skipbuild
```

> **When to use `skipbuild`:** This is useful when you need to manually control a deployment — for example, when migrating data, running a complex update that requires manual steps, or temporarily disabling automation on a specific environment without affecting others.

## Dependencies

- [Acquia CLI (acli)](https://github.com/acquia/cli) — must be available at `vendor/bin/acli`
- [Drush](https://www.drush.org/) — must be available at `vendor/bin/drush`
- PHP — required for the helper scripts (`helper/*.php`)

## Helper Scripts

| Script | Purpose |
|---|---|
| `helper/deploy.sh` | Default Drupal deployment commands |
| `helper/get-env-uuid.php` | Retrieves an environment UUID via ACLI |
| `helper/get-env-domains.php` | Retrieves active domains for an environment |
| `helper/get-task-status.php` | Prints the current status of a saved async task |
| `helper/wait-for-notification.php` | Polls async Acquia API operations until completion; exits non-zero if the task fails or times out |
