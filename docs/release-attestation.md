# Source release provenance

The tag workflow archives the verified Git commit and attests the exact
`.tar.gz` before uploading it as an Actions artifact. The archive includes
tracked project files, including checked-in generated deployment scripts and
vendored configuration. The attestation describes those bytes as part of
the source tree.

Sysmon currently has no public release-asset, package, or container publisher.
The Intune and Defender publishers deliver deployment content to a selected
tenant. The AMA package uses a privately prepared upstream MSI. Keep that
MSI, private package output, credentials, signing material, tenant receipts,
and deployment evidence outside the release source and release assets.

## Authorized release preflight

1. Record the reviewed full commit on the default branch. Complete the
   applicable [promotion evidence](release-evidence.md), and review the tagged
   workflow and archive contents, including generated scripts and third-party
   notices.
2. Inspect the effective tag rulesets for the exact `refs/tags/v*` namespace.
   Require active rules restricting updates and deletions and review every
   bypass actor. Allow creation only through the approved release process.
   Do not use a bypass to change or delete a release tag. Record the ruleset
   evidence before creating the tag. GitHub documents the [ruleset
   controls](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets).
3. After separate authorization, sign an annotated tag pointing directly at
   the reviewed commit with a GitHub-verifiable operator signing identity.
   Verify it locally with `git tag -v "$tag"` and compare
   `git rev-parse "refs/tags/$tag^{commit}"` to the reviewed commit before
   pushing the single exact tag. Record the tag object's SHA with
   `git rev-parse "refs/tags/$tag^{tag}"`. Keep the ref immutable on failure
   and resolve the failure before considering a new version.

The workflow requires GitHub's protected-ref signal, an exact remote
annotated tag with signature verification equal to Boolean `true`, and
agreement between the local tag object, its peeled commit, the event commit
and checkout HEAD. The commit must be reachable from the current default
branch. The protected-ref signal alone cannot establish the effective rules
or bypass permissions. GitHub's push event carries the commit identity.
A replacement annotation on the same commit could escape detection if it
predates both ref observations. The archive binds to the verified commit and
the workflow observes the tag object at run time. Keep the operator's
independent tag-object record and ruleset evidence.
[GitHub push event semantics](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#push)

## Verify the source archive

With an authenticated GitHub CLI that supports the [verification options](https://cli.github.com/manual/gh_attestation_verify),
set `tag`, `commit` (full reviewed SHA), and `run_id` in Bash. Use the Actions
run for the exact tag push and confirm its event, tag, full head SHA and
successful conclusion before downloading. Confirm the exact GitHub tag ref
and verified tag object still agree with the recorded tag object and commit
using the Git refs and tags API.

```bash
set -euo pipefail
repo=nathanmcnulty/azd-sysmon
artifact="azd-sysmon-${tag//\//-}"
download_dir="$(mktemp -d)"
gh run download "$run_id" --repo "$repo" --name "$artifact" --dir "$download_dir"
bundle="$download_dir/$artifact.tar.gz"
sha256sum "$bundle"
gh attestation verify "$bundle" --hostname github.com --repo "$repo" \
  --source-ref "refs/tags/$tag" --source-digest "$commit" \
  --signer-workflow "$repo/.github/workflows/release-attestation.yml" \
  --signer-digest "$commit" --predicate-type https://slsa.dev/provenance/v1 \
  --cert-oidc-issuer https://token.actions.githubusercontent.com \
  --deny-self-hosted-runners
```

Record the exact tag, tag object, commit, run URL, archive SHA-256, and
successful verification result. An expired or missing artifact, unavailable
verification, a mismatch, or a failed command blocks acceptance. Verify the
inner tarball bytes. GitHub's automatically generated source downloads and
the Actions download wrapper are distinct files.

## Publication gate

For any future public release, inventory the actual files to be distributed.
If publishing this source bundle, distribute the verified bytes and verify the
downloaded copy again. Every additional public release artifact requires its
own provenance on the exact distributed bytes and a corresponding verification
result. Add and review the producing and verifying path before publishing an
additional asset. Hold publication or omit the asset if evidence is missing.
A source attestation does not cover separately distributed scripts, packages,
binaries, or tenant-side execution.

The first signed tag, effective tag protection, hosted workflow and downloaded
attestation verification, any public publication, and native Windows, Intune
and Defender qualification remain pending.
