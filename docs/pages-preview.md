# Santiago Preview

The redesign lives on `t3/simplify-actionable-ui`. Pushing that branch runs **Check and deploy**, which builds the current `main` for the [original site](https://justmycode37.github.io/Santiago-de-Claude/) and places the branch build under [preview/](https://justmycode37.github.io/Santiago-de-Claude/preview/). Each directory has its own `version.js` with its source commit.

To install the preview on a phone, open the preview URL in the browser and choose **Add to Home Screen** or **Install app**. The install name is **Santiago Preview**. The two installations have different start URLs, service worker scopes, caches and preference keys. Both pages use the same site permissions.

GitHub Pages replaces the entire site on deployment. The workflow on `main` publishes only the original app. After a deployment from `main`, restore the preview through **Actions → Check and deploy → Run workflow**, selecting `t3/simplify-actionable-ui`. Deploying only `main` also provides a way to remove the preview when testing ends.

The `github-pages` environment must allow this branch to deploy. Only the two named branches are eligible in this workflow. Pull requests build and test without deploying.
