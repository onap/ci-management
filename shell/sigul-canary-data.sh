#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Linux Foundation
#
# Sigul canary, data stage: check what global-jjb's lf-sigul-sign-dir
# signed in the job's throwaway directory. Each file must carry an
# ASCII-armoured detached signature that verifies against the job's
# signing public key and was made by the release key the job expects.
echo "---> sigul-canary-data.sh"
set -eu -o pipefail

export GNUPGHOME
GNUPGHOME="$(mktemp -d)"
gpg --batch --quiet --import "${SIGNING_PUBKEY}"
count=0
while IFS= read -r -d '' file; do
    [[ -f "${file}.asc" ]] || { echo "ERROR: ${file} has no signature"; exit 1; }
    status="$(gpg --batch --status-fd 1 --verify "${file}.asc" "${file}" 2>/dev/null)" || {
        echo "ERROR: the signature on ${file} does not verify"
        exit 1
    }
    grep -q "^\[GNUPG:\] VALIDSIG [0-9A-F]* .* ${EXPECTED_PRIMARY}$" <<< "${status}" || {
        echo "ERROR: ${file} is not signed by key ${EXPECTED_PRIMARY}"
        exit 1
    }
    count=$((count + 1))
done < <(find "${SIGN_DIR}" -type f ! -name "*.asc" -print0)
[[ ${count} -gt 0 ]] || { echo "ERROR: nothing to check in ${SIGN_DIR}"; exit 1; }
echo "INFO: ${count} file(s) signed by ${EXPECTED_PRIMARY}"
rm -rf "${GNUPGHOME}" "${SIGN_DIR}"
# lf-sigul-sign-dir's cleanup leaves the unpacked archive, which the tag
# stage's sigul-configuration.sh would refuse to overwrite.
rm -f "${HOME}/sigul.tar.xz"
