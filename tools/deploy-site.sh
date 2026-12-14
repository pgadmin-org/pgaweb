#!/bin/bash
#
# Deploy the current main branch to the live site.
#
# This is the SSH forced command for the deployment key in ~pgaweb/.ssh/
# authorized_keys, which the Deploy workflow uses from the self-hosted
# publishing runner; see tools/README.md for the installation. sshd runs this
# instead of whatever the client asked for, and the client's request, which is
# in SSH_ORIGINAL_COMMAND, is ignored entirely: there are no arguments, so the
# only thing a holder of the key can do is deploy whatever is on origin/main
# already, which anybody able to push there could have arranged anyway.
#
# The installed copy lives outside the checkout (/usr/local/sbin), and is owned
# by root, deliberately: the build below runs code from the repository as
# pgaweb, so a copy anywhere pgaweb can write could be rewritten by the very
# deployment it is running. Update the installed copy by hand when this file
# changes.
#
# It does what used to be done interactively (git pull, npm run build, then a
# restart of uwsgi and varnish), plus the database migrations, but restarts
# nothing: uWSGI is reloaded through the pginfra restarter, and Varnish has its
# cache banned rather than the service restarted.

set -euo pipefail

# Fixed, rather than inherited from the SSH session. npm starts with
# `#!/usr/bin/env node`, so node is found through this as well.
export PATH=/usr/bin:/bin

SITE_ROOT=/var/www/pgaweb
BRANCH=main
# The same virtualenv load-docs.sh and update-docs.sh use.
VENV=/usr/share/python3/pginfra-virtualenv-django52-py3

# Two deployments at once would race over node_modules and the compiled
# assets. The workflow's concurrency group prevents that from GitHub, but not
# against somebody deploying by hand at the same moment. The lock is taken on
# the checkout itself, which pgaweb already owns, so there is no lock file to
# name, place or clean up.
exec 9< "${SITE_ROOT}"
/usr/bin/flock -n 9 || {
    echo "Another deployment is already running." >&2; exit 1; }

cd "${SITE_ROOT}"

OLD=$(/usr/bin/git rev-parse HEAD)
/usr/bin/git fetch --quiet origin "${BRANCH}"

# --ff-only rather than a plain pull: if the checkout has local commits or has
# diverged, stop and leave it for a human rather than merging on the server.
/usr/bin/git merge --ff-only --quiet "origin/${BRANCH}"
NEW=$(/usr/bin/git rev-parse HEAD)

if [ "${OLD}" = "${NEW}" ]; then
    echo "Already at ${NEW}; rebuilding and reloading anyway."
else
    echo "Updated ${OLD} -> ${NEW}:"
    /usr/bin/git log --oneline "${OLD}..${NEW}"
fi

changed() {
    [ "${OLD}" != "${NEW}" ] && \
        ! /usr/bin/git diff --quiet "${OLD}" "${NEW}" -- "$@"
}

# A build against a node_modules that no longer matches the lock file is how
# a deployment succeeds whilst shipping the wrong dependencies.
if changed package-lock.json; then
    echo "package-lock.json changed; reinstalling the node modules."
    /usr/bin/npm ci --no-audit --no-fund
fi

/usr/bin/npm run build

# Run unconditionally: with nothing pending it is a no-op, and that is simpler
# than deciding from the diff, which would miss a migration left unapplied by
# an earlier failed deployment. Each migration is a transaction on PostgreSQL,
# so one that fails rolls back and stops the deployment here.
#
# This is not quite before the new code is serving. The pginfra restarter
# reloads uWSGI by itself a few seconds after any .py file under pgaweb/
# changes, so a merge touching one can have the new code briefly running
# against the old schema whilst the build is still going. Deploying by hand
# has always had the same window, and closing it would need root on the
# restarter.
"${VENV}/bin/python" manage.py migrate --noinput

# The virtualenv is a system package, so the Python dependencies are not this
# script's to install, but a change to them must not pass unnoticed either.
# The ::warning:: prefix makes GitHub Actions show it on the run's summary.
if changed requirements.txt; then
    echo "::warning::requirements.txt changed in this deployment; the virtualenv was not updated."
fi

# Reload uWSGI. The pginfra restarter (/pginfra/sbin/uwsgi_auto_restarter.py)
# watches only the project package, pgaweb/, so a deployment that changes only
# another app, download/views.py say, would otherwise leave the old code
# running. Touching a watched .py file triggers its graceful reload without
# changing the file's contents, and needs no privileges beyond owning the
# checkout.
/usr/bin/touch pgaweb/wsgi.py

# Empty the Varnish cache, which is what restarting it was for. The same ban
# purge-cache.sh issues, and the one command pgaweb may run as root, by a
# single line in /etc/sudoers.d/pgaweb-deploy.
/usr/bin/sudo -n /usr/bin/varnishadm "ban req.url ~ ."

echo "Deployed ${NEW}."
