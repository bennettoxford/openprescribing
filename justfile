set default-list
set dotenv-load

base_dir := shell("git rev-parse --show-toplevel")

browserstacklocal_service := "browserstacklocal"
dev_service := "dev"
postgis_service := "postgis"
test_service := "test"

# These just variables are exported to recipes as environment variables. The values of
# the DB_* just/environment variables come from the postgis service (see
# docker-compose.yml).
export BROWSERSTACK_BUILD_NAME := ""
export BROWSERSTACK_PROJECT_NAME := ""
export DB_NAME := "openprescribing-test"
export DB_PASS := "pass"
export DB_USER := "user"
export DJANGO_SETTINGS_MODULE := "openprescribing.settings.local"
export MAILGUN_API_KEY := "mailgun_api_key"
export MAILGUN_WEBHOOK_PASS := "mailgun_webhook_pass"
export MAILGUN_WEBHOOK_USER := "mailgun_webhook_user"
export SECRET_KEY := "secret_key"

# Local recipes
# --------------------------------------------------------------------------------------

# Clear an existing, or create a new, virtual environment
clear:
    uv venv --clear

# Run the code quality checks but don't modify any files
check: _check-docker-compose
    ./scripts/lint.sh

_check-docker-compose:
    docker compose config --quiet

# Install development requirements into the virtual environment
devenv: && install-pre-commit
    uv pip sync requirements.txt requirements.dev.txt

# Install the pre-commit Git hook for the pre-commit Python package
install-pre-commit:
    test -f {{ base_dir }}/.git/hooks/pre-commit || uv run pre-commit install

_compile-requirements extension package:
    #!/usr/bin/env bash
    set -euo pipefail

    if just --show {{ package }} &>/dev/null; then
        echo "Error: {{ package }} is a recipe not a package"
        exit 1
    fi

    uv pip compile \
      --quiet \
      {{ if package == "all" { "--upgrade" } else { "--upgrade-package " + package } }} \
      --no-header \
      --unsafe-package setuptools \
      --no-strip-extras \
      --output-file requirements{{ extension }}.txt requirements{{ extension }}.in

# Compile (but don't install) requirements for the production environment
[arg("package", help="Upgrade only the given package")]
compile-prod-requirements package="all": (_compile-requirements "" package)

# Compile (but don't install) requirements for the development environment
[arg("package", help="Upgrade only the given package")]
compile-dev-requirements package="all": (_compile-requirements ".dev" package)

# Run `manage.py`
manage *args: db
    uv run openprescribing/manage.py {{ args }}

# Run `manage.py migrate`
migrate *args: (manage "migrate" args)

# Run `manage.py runserver`
run *args: (manage "runserver" args)

# Run with Gunicorn for development and testing
[env("DJANGO_SETTINGS_MODULE", "openprescribing.settings.production")]
[env("GUNICORN_LOG_LEVEL", "info")]
[env("GUNICORN_NUM_WORKERS", "1")]
[env("GUNICORN_TIMEOUT", "30")]
[env("OTEL_EXPORTER_OTLP_ENDPOINT", "https://api.honeycomb.io")]
[env("PORT", "8000")]
[env("VIRTUALENV_PATH", ".venv")]
run-gunicorn: db
    bin/gunicorn_start

# Run the tests (see TESTING.md)
[env("DJANGO_SETTINGS_MODULE", "openprescribing.settings.test")]
[group("Testing")]
test *args: db
    cd openprescribing && uv run coverage run manage.py test {{ args }}

# Run the functional tests (see TESTING.md)
[env("TEST_SUITE", "functional")]
[group("Testing")]
test-functional *args:
    {{ just_executable() }} test {{ args }}

# Run the non-functional tests (see TESTING.md)
[env("TEST_SUITE", "nonfunctional")]
[group("Testing")]
test-nonfunctional *args:
    {{ just_executable() }} test {{ args }}

# Run the functional tests using BrowserStack's local agent (see TESTING.md)
[env("USE_BROWSERSTACK", "1")]
[group("Testing")]
test-browserstack-functional *args: browserstacklocal
    BROWSERSTACK_LOCAL_IDENTIFIER={{ env("BROWSERSTACK_LOCAL_IDENTIFIER", "") }} \
    {{ just_executable() }} test-functional {{ args }}

# Install the Node.js dependencies
[group("Assets")]
assets-install:
    cd openprescribing/media/js && npm install

# Build the Node.js assets
[group("Assets")]
assets-build:
    cd openprescribing/media/js && npm run build

# Run `manage.py collectstatic`
[group("Assets")]
collectstatic *args: (manage "collectstatic --clear --no-input" args)

# Clean (remove) the built Node.js assets and the collected static files
[group("Assets")]
assets-clean:
    git clean --force -dX -- openprescribing/static
    rm --force --recursive openprescribing/assets

# Download the latest version of the MatrixStore
[group("Services")]
matrixstore-download:
    scripts/download_matrixstore.sh largeweb2.ebmdatalab.net /mnt/database/matrixstore

# Set the live version of the MatrixStore
[group("Services")]
matrixstore-set-live *args: (manage "matrixstore_set_live" args)

# Docker recipes
# --------------------------------------------------------------------------------------

# Start the database container
[group("Services")]
db:
    docker compose up --detach --wait {{ postgis_service }}

# Remove the existing database container, and its associated network and volume
[group("Services")]
@db-clean:
    # need not depend on db, because a down without a previous up is a no-op
    @docker compose down --volumes {{ postgis_service }}

# Access a database shell running inside the database container
[group("Services")]
db-shell: db
    docker compose exec {{ postgis_service }} bash -c 'psql --username "$POSTGRES_USER" "$POSTGRES_DB"'

# Load a subset of the production database's tables into a new development database
[confirm("This will remove the existing development database. Do you wish to continue? (y/n)")]
[group("Services")]
db-load:
    #!/usr/bin/env bash
    set -euo pipefail

    # Dump a subset of the production database's tables *before* removing the existing
    # development database. If there's an issue, e.g. with connectivity, then we won't
    # loose the existing development database.
    dump_file=$(mktemp)
    trap 'rm -f "$dump_file"' EXIT INT TERM

    # Postgres 16.10 added the \restrict and \unrestrict meta commands (other major
    # releases did, too). We run >= 16.10 in production, but 16.4 in development, so we
    # have to remove these meta commands from the dump file. (Eventually, we will
    # upgrade development, but right now postgis/postgis:16 targets 16.9.)
    scripts/dump_table_data.sh | grep --extended-regexp --invert-match '^\\(restrict|unrestrict)' > "$dump_file"

    {{ just_executable() }} db-clean
    {{ just_executable() }} db
    {{ just_executable() }} migrate

    docker compose exec --no-tty {{ postgis_service }} bash -c 'psql --single-transaction --set=ON_ERROR_STOP=1 --username "$POSTGRES_USER" "$POSTGRES_DB"' < "$dump_file"

# Start the BrowserStackLocal container (see TESTING.md)
[group("Services")]
browserstacklocal:
    docker compose up --detach --wait {{ browserstacklocal_service }}

# Start a development container
docker-devenv:
    # Unlike `up`, `run` doesn't create the ports that are specified by
    # docker-compose.yml by default. These ports are needed for connecting to the Django
    # development web server, so we pass `--service-ports` to create them.
    docker compose run --rm --service-ports {{ dev_service }}

# Run the tests in a container (see TESTING.md)
[group("Testing")]
docker-test:
    #!/usr/bin/env bash
    set -euxo pipefail

    # The test service expects credentials for BigQuery/GCS to be in
    # /code/google-credentials.json on the guest, which maps to google-credentials.json
    # on the host. We're not going to change this, at least not now. When running
    # locally, however, we don't want a user to copy credentials and we don't want
    # google-credentials.json to remain on the host for longer than necessary, for fear
    # of them ending up in Git or an image.
    DST_ADC_PATH=google-credentials.json
    if [[ -f "$DST_ADC_PATH" ]]; then
        # We're probably running in CI.
        echo "Using credentials in $DST_ADC_PATH"
    else
        # We're probably running locally.
        SRC_ADC_PATH="$(gcloud info --format='value(config.paths.global_config_dir)')/application_default_credentials.json"
        echo "Copying credentials from $SRC_ADC_PATH to $DST_ADC_PATH"
        trap 'rm "$DST_ADC_PATH"' EXIT INT TERM
        cp $SRC_ADC_PATH $DST_ADC_PATH
    fi

    docker compose run --rm --quiet-pull {{ test_service }}

# Run the functional tests in a container (see TESTING.md)
[env("TEST_SUITE", "functional")]
[group("Testing")]
docker-test-functional:
    {{ just_executable() }} docker-test

# Run the non-functional tests in a container (see TESTING.md)
[env("TEST_SUITE", "nonfunctional")]
[group("Testing")]
docker-test-nonfunctional:
    {{ just_executable() }} docker-test

# Run the functional tests in a container using BrowserStack's local agent (see TESTING.md)
[env("USE_BROWSERSTACK", "1")]
[group("Testing")]
docker-test-browserstack-functional:
    {{ just_executable() }} docker-test-functional

# Build the base and test images
[confirm("This will remove the existing base and test images. Do you wish to continue? (y/n)")]
[group("Images")]
docker-build-images:
    #!/usr/bin/env bash
    set -euxo pipefail

    base_image=ghcr.io/bennettoxford/openprescribing-py312-base:latest
    test_image=ghcr.io/bennettoxford/openprescribing-py312-test:latest

    # First, remove the existing images, if they exist. We want to be sure that we're
    # building the new test image on the new base image, and not on the old base image.
    for image in "$base_image" "$test_image"; do
        if docker image inspect "$image" >/dev/null 2>&1; then
            docker image rm "$image"
        fi
    done

    # Now, build the images. We use `buildx build` rather than `compose build`, because
    # the services are missing build configurations. The dot sets the build context to
    # the current directory.

    # Build the new base image. This corresponds to the test-production service.
    docker buildx build --platform linux/amd64 --file Dockerfile --tag "$base_image" .

    # Build the new test image. This corresponds to the test service.
    docker buildx build --platform linux/amd64 --file Dockerfile-test --tag "$test_image" .

# Push the base and test images to GHCR
[confirm("This will push the base and test images to GHCR. Do you wish to continue? (y/n)")]
[group("Images")]
docker-push-images:
    docker image push ghcr.io/bennettoxford/openprescribing-py312-base:latest
    docker image push ghcr.io/bennettoxford/openprescribing-py312-test:latest
