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
front end and applies any pending migrations. It restarts nothing: it touches `pgaweb/wsgi.py`, which the pginfra
restarter watches, so that uWSGI is reloaded gracefully, and bans everything in the Varnish cache as `purge-cache.sh`
does. It does not update the virtualenv, which is a system package; if `requirements.txt` changes, it raises a warning
on the workflow run.

The migrations run as *pgaweb* with the site's own database settings, so that role must be able to alter the site's
tables, which it needs to own.

### Setting it up

The installed copy of the script lives outside the checkout and is owned by root, because the build runs repository
code as *pgaweb* and so must not be able to change the steps that deploy it, and the workflow uses its own key pair
rather than the publishing key, so that each key does one thing. In order:

1. On the web server, as root, install the script, and again whenever it changes:

   ```sh
   install -m 755 /var/www/pgaweb/tools/deploy-site.sh /usr/local/sbin/pgaweb-deploy
   ```

2. On the web server, allow the *pgaweb* user the cache ban, which needs root, and nothing else, in
   `/etc/sudoers.d/pgaweb-deploy` (edit with `visudo -f`):

   ```
   pgaweb ALL=(root) NOPASSWD: /usr/bin/varnishadm ban req.url ~ .
   ```

3. On the publishing runner, as the runner's user, generate the key pair with no passphrase:

   ```sh
   ssh-keygen -t ed25519 -N '' -C 'pgaweb-publish@runner' -f ~/.ssh/pgaweb-publish
   ```

   The runner checks the web server's host key strictly, so make sure its `known_hosts` holds it.

4. On the web server, add the public half to `~pgaweb/.ssh/authorized_keys`:

   ```
   restrict,command="/usr/local/sbin/pgaweb-deploy" ssh-ed25519 <...PUBLIC-KEY...> pgaweb-publish@runner
   ```

5. In the repository settings, create the `website` environment, with a required reviewer and deployment branches
   limited to `main`, and give it these variables:

   * `DEPLOY_SSH_TARGET`: `pgaweb@<web server>`;
   * `DEPLOY_SSH_KEY`: the private key's path on the runner, which can be left unset if it is `~/.ssh/pgaweb-publish`.
