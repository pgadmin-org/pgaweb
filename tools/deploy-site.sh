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
# The installed copy lives outside the checkout (/usr/local/sbin), deliberately,
# so that the code being deployed cannot rewrite the steps that deploy it.
# Update the installed copy by hand when this file changes.
#
# It does by hand what used to be done interactively:
#
#   sudo su - pgaweb; cd /var/www/pgaweb; git pull; npm run build
#   sudo systemctl restart uwsgi varnishd
#
# plus the database migrations, which that sequence used to leave out.

set -euo pipefail

SITE_ROOT=/var/www/pgaweb
BRANCH=main
# The same virtualenv load-docs.sh and update-docs.sh use.
VENV=/usr/share/python3/pginfra-virtualenv-django52-py3
LOCK=/tmp/pgaweb-deploy.lock

# `su -` gives a login environment, which is where npm may have been put on
# the PATH; a forced command over SSH does not get one, so read the profile
# here to build with the same tools as an interactive deployment would.
if [ -r "${HOME}/.profile" ]; then
    set +u
    # shellcheck disable=SC1091
    . "${HOME}/.profile"
    set -u
fi

command -v npm > /dev/null || {
    echo "npm is not on the PATH for $(id -un)." >&2; exit 1; }

# Two deployments at once would race over node_modules and the compiled
# assets. The workflow's concurrency group prevents that from GitHub, but not
# against somebody deploying by hand at the same moment.
exec 9> "${LOCK}"
flock -n 9 || { echo "Another deployment is already running." >&2; exit 1; }

cd "${SITE_ROOT}"

OLD=$(git rev-parse HEAD)
git fetch --quiet origin "${BRANCH}"

# --ff-only rather than a plain pull: if the checkout has local commits or has
# diverged, stop and leave it for a human rather than merging on the server.
git merge --ff-only --quiet "origin/${BRANCH}"
NEW=$(git rev-parse HEAD)

if [ "${OLD}" = "${NEW}" ]; then
    echo "Already at ${NEW}; rebuilding and restarting anyway."
else
    echo "Updated ${OLD} -> ${NEW}:"
    git log --oneline "${OLD}..${NEW}"
fi

changed() {
    [ "${OLD}" != "${NEW}" ] && \
        ! git diff --quiet "${OLD}" "${NEW}" -- "$@"
}

# A build against a node_modules that no longer matches the lock file is how
# a deployment succeeds whilst shipping the wrong dependencies.
if changed package-lock.json; then
    echo "package-lock.json changed; reinstalling the node modules."
    npm ci --no-audit --no-fund
fi

npm run build

# Run unconditionally: with nothing pending it is a no-op, and that is simpler
# than deciding from the diff, which would miss a migration left unapplied by
# an earlier failed deployment. It runs before the restart, so the new code
# never serves against the old schema; each migration is a transaction on
# PostgreSQL, so one that fails rolls back and stops the deployment here,
# with the old code still running.
"${VENV}/bin/python" manage.py migrate --noinput

# The virtualenv is a system package, so the Python dependencies are not this
# script's to install, but a change to them must not pass unnoticed either.
# The ::warning:: prefix makes GitHub Actions show it on the run's summary.
if changed requirements.txt; then
    echo "::warning::requirements.txt changed in this deployment; the virtualenv was not updated."
fi

# Allowed by exactly one line in /etc/sudoers.d/pgaweb-deploy.
sudo -n /usr/bin/systemctl restart uwsgi varnishd

echo "Deployed ${NEW}."
