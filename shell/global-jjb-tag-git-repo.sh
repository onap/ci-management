#!/bin/bash
# SPDX-License-Identifier: EPL-1.0
##############################################################################
# Copyright (c) 2019 The Linux Foundation and others.
#
# All rights reserved. This program and the accompanying materials
# are made available under the terms of the Eclipse Public License v1.0
# which accompanies this distribution, and is available at
# http://www.eclipse.org/legal/epl-v10.html
##############################################################################
#
# tag-git-repo, copied unmodified from shell/release-job.sh of
# lfit/releng-global-jjb v0.98.0 (b466e52e6faa59cbc1735b2a854e64b828bc8805),
# the release the global-jjb submodule here pins. The Sigul canary embeds it
# when the job is generated, so the job runs the reviewed copy and never
# sources code from its workspace. Copy it again, unmodified, when the
# submodule moves to a release that changes it:
#
#   sed -n '/^tag-git-repo(){$/,/^}$/p' global-jjb/shell/release-job.sh
#
tag-git-repo(){
    if [[ $TAG_RELEASE == false ]]; then
        echo "INFO: Skipping code repo tag"
        return
    fi

    if [[ -z ${GERRIT_URL:-} ]]; then
        GIT_REPO_BASE=github
    else
        GIT_REPO_BASE=gerrit
    fi

    echo "INFO: tag repo with $GIT_TAG"
    # Import public signing key
    gpg --import "$SIGNING_PUBKEY"
    if type=$(git cat-file -t "$GIT_TAG"); then
        if [[ $type == "tag" ]]; then
            echo "INFO: Repo already has signed tag $GIT_TAG, nothing to do"
        else
            echo "ERROR: Repo has lightweight tag $GIT_TAG, blocks push of signed tag"
            exit 1
        fi
    else
        echo "INFO: Repo has not yet been tagged $GIT_TAG"
        git tag -am "${PROJECT//\//-} $GIT_TAG" "$GIT_TAG"

        SIGUL_MAX_RETRIES="${SIGUL_MAX_RETRIES:-5}"
        SIGUL_RETRY_DELAY="${SIGUL_RETRY_DELAY:-15}"

        if [[ -n "${SIGUL_CLIENT_IMAGE:-}" ]]; then
            # The Sigul client image the job names, and nothing else: see
            # sigul-sign-dir.sh. The repository, HOME (with the client's
            # NSS database) and the managed files' directories are mounted
            # at the same paths; the image runs as the agent's user.
            echo "INFO: Signing git tag in the Sigul client image ${SIGUL_CLIENT_IMAGE}"
            docker pull "${SIGUL_CLIENT_IMAGE}"
            declare -A seen=()
            mounts=()
            for dir in "$(pwd)" "${HOME}" "$(dirname "${SIGUL_CONFIG}")" \
                    "$(dirname "${SIGUL_PASSWORD}")"; do
                if [[ -z "${seen[$dir]:-}" ]]; then
                    seen[$dir]=1
                    mounts+=(--mount "type=bind,source=${dir},target=${dir}")
                fi
            done
            docker run --rm -i \
                --security-opt label=disable \
                -u "$(id -u):$(id -g)" \
                -e HOME="${HOME}" \
                -e USER="${USER:-jenkins}" \
                -e SIGUL_KEY="${SIGUL_KEY}" \
                -e SIGUL_CONFIG="${SIGUL_CONFIG}" \
                -e SIGUL_PASSWORD="${SIGUL_PASSWORD}" \
                -e GIT_TAG="${GIT_TAG}" \
                -e SIGUL_MAX_RETRIES="${SIGUL_MAX_RETRIES}" \
                -e SIGUL_RETRY_DELAY="${SIGUL_RETRY_DELAY}" \
                "${mounts[@]}" \
                -w "$(pwd)" \
                --entrypoint bash \
                "${SIGUL_CLIENT_IMAGE}" -s <<'SIGN'
set -eu -o pipefail
for attempt in $(seq 1 "${SIGUL_MAX_RETRIES}"); do
    if sigul --batch -c "${SIGUL_CONFIG}" sign-git-tag \
            "${SIGUL_KEY}" "${GIT_TAG}" < "${SIGUL_PASSWORD}"; then
        echo "INFO: Successfully signed git tag (attempt ${attempt}/${SIGUL_MAX_RETRIES})"
        exit 0
    fi
    if [[ ${attempt} -lt ${SIGUL_MAX_RETRIES} ]]; then
        echo "WARN: sigul sign-git-tag failed (attempt ${attempt}/${SIGUL_MAX_RETRIES})," \
            "retrying in ${SIGUL_RETRY_DELAY}s..."
        sleep "${SIGUL_RETRY_DELAY}"
    fi
done
echo "ERROR: sigul sign-git-tag failed after ${SIGUL_MAX_RETRIES} attempts"
exit 1
SIGN
        elif command -v sigul &>/dev/null; then
            # Native sigul available (CentOS 7)
            echo "INFO: Using native sigul for git tag signing"
            for attempt in $(seq 1 "$SIGUL_MAX_RETRIES"); do
                if sigul --batch -c "$SIGUL_CONFIG" sign-git-tag \
                        "$SIGUL_KEY" "$GIT_TAG" < "$SIGUL_PASSWORD"; then
                    echo "INFO: Successfully signed git tag (attempt $attempt/$SIGUL_MAX_RETRIES)"
                    break
                fi
                if [[ $attempt -lt $SIGUL_MAX_RETRIES ]]; then
                    echo "WARN: sigul sign-git-tag failed" \
                        "(attempt $attempt/$SIGUL_MAX_RETRIES)," \
                        "retrying in ${SIGUL_RETRY_DELAY}s..."
                    sleep "$SIGUL_RETRY_DELAY"
                else
                    echo "ERROR: sigul sign-git-tag failed after $SIGUL_MAX_RETRIES attempts"
                    exit 1
                fi
            done
        elif command -v docker &>/dev/null; then
            # Use Docker container for signing (Ubuntu/CentOS 8+)
            echo "INFO: sigul not available natively, using Docker container for git tag signing"

            # Download Dockerfile and entrypoint scripts from upstream
            # shellcheck disable=SC2140
            wget -q -O "${WORKSPACE}/sigul-sign.sh" "https://raw.githubusercontent.com/"\
"lfit/releng-global-jjb/${GLOBAL_JJB_VERSION}/shell/sigul-sign.sh"
            # shellcheck disable=SC2140
            wget -q -O "${WORKSPACE}/sigul-sign-git-tag.sh" "https://raw.githubusercontent.com/"\
"lfit/releng-global-jjb/${GLOBAL_JJB_VERSION}/shell/sigul-sign-git-tag.sh"
            # shellcheck disable=SC2140
            wget -q -O "${WORKSPACE}/Dockerfile" "https://raw.githubusercontent.com/"\
"lfit/releng-global-jjb/${GLOBAL_JJB_VERSION}/docker/Dockerfile"

            # Validate downloaded files are non-empty
            for f in "${WORKSPACE}/sigul-sign.sh" \
                     "${WORKSPACE}/sigul-sign-git-tag.sh" \
                     "${WORKSPACE}/Dockerfile"; do
                if [[ ! -s "$f" ]]; then
                    echo "ERROR: Downloaded file is empty: $f"
                    exit 1
                fi
            done

            docker build --no-cache \
                -f "${WORKSPACE}/Dockerfile" \
                -t sigul-sign "${WORKSPACE}"

            # Verify sigul is available in the built image
            echo "INFO: Verifying sigul installation in Docker image..."
            docker run --rm --entrypoint /bin/bash \
                sigul-sign -c "sigul --version" || {
                echo "ERROR: sigul not found in Docker image." \
                    "Check yum install logs above."
                exit 1
            }

            # shellcheck disable=SC2140
            docker run --rm \
                --entrypoint /bin/bash \
                -e SIGUL_KEY="${SIGUL_KEY}" \
                -e SIGUL_PASSWORD="${SIGUL_PASSWORD}" \
                -e SIGUL_CONFIG="${SIGUL_CONFIG}" \
                -e GIT_TAG="${GIT_TAG}" \
                -e WORKSPACE="${WORKSPACE}" \
                -e SIGUL_MAX_RETRIES="${SIGUL_MAX_RETRIES}" \
                -e SIGUL_RETRY_DELAY="${SIGUL_RETRY_DELAY}" \
                --security-opt label:disable \
                --mount type=bind,source="/w/workspace",target="/w/workspace" \
                --mount type=bind,source="/home/jenkins",target="/home/jenkins" \
                -u root:root \
                -w "$(pwd)" \
                sigul-sign /sigul-sign-git-tag.sh \
                && docker_rc=$? || docker_rc=$?
            # Restore ownership after container run
            sudo chown -R jenkins:jenkins "$(pwd)" || true
            if [[ $docker_rc -ne 0 ]]; then
                echo "ERROR: Docker sigul sign-git-tag failed" \
                    "with exit code $docker_rc"
                exit "$docker_rc"
            fi
        else
            echo "ERROR: Neither sigul nor docker available. Cannot sign git tag."
            exit 1
        fi
        echo "INFO: Verifying signature for $PROJECT:"
        echo "INFO: git tag -v $GIT_TAG"
        if ! git tag -v "$GIT_TAG"; then
            echo "ERROR: git tag signature verification failed" \
                "for $GIT_TAG"
            exit 1
        fi

        ########## Merge Part ##############
        if [[ "$JOB_NAME" =~ "merge" ]] && [[ "$DRY_RUN" = false ]]; then
            echo "INFO: Running merge, pushing tag"
            if [[ $GIT_REPO_BASE == "gerrit" ]]; then
                gerrit_ssh=$(echo "$GERRIT_URL" | awk -F"/" '{print $3}')
                git remote set-url origin ssh://"$RELEASE_USERNAME"@"$gerrit_ssh":29418/"$PROJECT"
                echo -e "Host $gerrit_ssh\n\tStrictHostKeyChecking no\n" >> ~/.ssh/config
                chmod 600 ~/.ssh/config
            else
                git remote set-url origin "$GIT_CLONE_URL""$RELEASE_USERNAME"/"$PROJECT".git
            fi
            git config user.name "$RELEASE_USERNAME"
            git config user.email "$RELEASE_EMAIL"
            echo "INFO: push tag: $GIT_TAG"
            git push origin "$GIT_TAG"
            # Check if sentinal file exists
            if [[ -f .testhash ]]; then
                echo "INFO: push code bundle"
                git push origin "HEAD:${GERRIT_REFSPEC}"
            fi
        fi
    fi
}
