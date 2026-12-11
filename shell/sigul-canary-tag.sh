#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Linux Foundation
#
# Sigul canary, tag stage: sign a tag with global-jjb's tag-git-repo in a
# throwaway repository with no remote. The function comes from
# global-jjb-tag-git-repo.sh, which the job embeds ahead of this script
# when it is generated: the job checks nothing out and runs no code from
# its workspace. tag-git-repo signs the tag through Sigul and checks it
# with 'git tag -v'; it pushes only when the job name contains "merge",
# which this job's never does, and there is no remote to push to. The
# signature must come from the release key the job expects.
echo "---> sigul-canary-tag.sh"
set -eu -o pipefail

declare -F tag-git-repo > /dev/null || {
    echo "ERROR: tag-git-repo is not defined; the job must embed global-jjb-tag-git-repo.sh"
    exit 1
}
if [[ "${JOB_NAME}" == *merge* ]]; then
    echo "ERROR: tag-git-repo pushes in a job named *merge*: ${JOB_NAME}"
    exit 1
fi

repo="$(mktemp -d "${WORKSPACE}/sigul-canary-repo.XXXXXX")"
cd "${repo}"
git init -q
git config user.name "Sigul canary"
git config user.email "noreply@onap.org"
echo "Sigul canary ${BUILD_TAG}: not a release" > CANARY
git add CANARY
git commit -q -m "Sigul canary ${BUILD_TAG}"
[[ -z "$(git remote)" ]] || { echo "ERROR: the throwaway repository has a remote"; exit 1; }

# What tag-git-repo reads besides the Sigul variables already set; the
# sourced function reads them, which shellcheck cannot see.
# shellcheck disable=SC2034
{
    TAG_RELEASE=true
    GERRIT_URL="${GERRIT_URL:-}"
    PROJECT="sigul-canary"
    GIT_TAG="sigul-canary-${BUILD_NUMBER}"
    DRY_RUN=true
}
export GNUPGHOME="${repo}.gnupg"
mkdir -m 700 "${GNUPGHOME}"
tag-git-repo

# tag-git-repo verified the signature; also require the expected key.
status="$(git verify-tag --raw "${GIT_TAG}" 2>&1)"
grep -q "^\[GNUPG:\] VALIDSIG [0-9A-F]* .* ${EXPECTED_PRIMARY}$" <<< "${status}" || {
    echo "ERROR: tag ${GIT_TAG} is not signed by key ${EXPECTED_PRIMARY}"
    echo "${status}"
    exit 1
}
echo "INFO: tag ${GIT_TAG} signed by ${EXPECTED_PRIMARY}; not pushed"
cd "${WORKSPACE}"
rm -rf "${repo}" "${GNUPGHOME}"
