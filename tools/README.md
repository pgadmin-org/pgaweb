# pgaweb Tools

This directory contains various scripts used to manage www.pgadmin.org and pgAdmin downloads.

**Most are very system-specific; don't expect them to work for you!!**

On the production web server, all scripts **must** be run as the *pgaupload* user.

## create_release.py

This script is called as part of the release process, through the `create-release` verb of the publishing wrapper
(`pkg/publish/pga-publish` in the pgadmin4 repo) which the GitHub Actions workflows reach over SSH. It creates all the
required objects in the website database for a new release.

## load-docs.sh

This script is called as part of the release process, through the `load-docs` verb of the publishing wrapper. It
unpacks the docs for the version of pgAdmin specified on the command line, and loads them into the website database.

Because the tarball it unpacks is built elsewhere and lands in a tree that an upload key can write to, the script
treats it as untrusted input and vets the member list before unpacking anything; the comments in the script explain
what each check is there to stop.

## purge-cache.sh

This script is called as part of the release process, through the `purge-cache` verb of the publishing wrapper. It
purges the entire Varnish cache that sits in front of Nginx.

## update-docs.sh

This script is run from cron on the web server, twice an hour, as the *pgaupload* user, and is not part of the release
process. It updates the git checkout of pgAdmin at /var/www/pgaweb/static/docs/pgadmin4-dev, and then rebuilds the HTML
docs which are subsequently loaded into the website database as the 'dev' docs.

## deploy-site.sh

This script deploys the main branch to the live site, and is the only thing the Deploy workflow
(`.github/workflows/deploy.yml`) can run. Unlike the scripts above it runs as the *pgaweb* user, because that user owns
the checkout. It fast-forwards `/var/www/pgaweb` to `origin/main`, runs `npm ci` if the lock file changed, builds the
front end, applies any pending migrations and restarts uWSGI and Varnish. It does not update the virtualenv, which is a
system package; if `requirements.txt` changes, it raises a warning on the workflow run.

The migrations run as *pgaweb* with the site's own database settings, so that role must be able to alter the site's
tables, which it needs to own.

The installed copy lives outside the checkout, so that a commit cannot change the steps that deploy it. To install or
update it, as root on the web server:

```sh
install -m 755 /var/www/pgaweb/tools/deploy-site.sh /usr/local/sbin/pgaweb-deploy
```

The restart needs root, so the *pgaweb* user is allowed that one command and nothing else, in
`/etc/sudoers.d/pgaweb-deploy` (edit with `visudo -f`):

```
pgaweb ALL=(root) NOPASSWD: /usr/bin/systemctl restart uwsgi varnishd
```

The workflow uses its own key pair rather than the publishing key, so that each key does one thing. Generate it on the
publishing runner, as the runner's user, with no passphrase, at `~/.ssh/pgaweb-deploy` (or set the `DEPLOY_SSH_KEY`
repository variable to wherever it is), and add the public half to `~pgaweb/.ssh/authorized_keys`:

```
restrict,command="/usr/local/sbin/pgaweb-deploy" ssh-ed25519 <...DEPLOY-KEY...> pgaweb-deploy@runner
```

In the repository settings:

* set the `DEPLOY_SSH_TARGET` variable to `pgaweb@<web server>`;
* create the `website` environment, with a required reviewer and deployment branches limited to `main`;
* allow the repository to use the runner group that holds the `publish` runner, limited to
  `pgadmin-org/pgaweb/.github/workflows/deploy.yml@refs/heads/main`.

The runner checks the web server's host key strictly, so its `known_hosts` must already hold it.
