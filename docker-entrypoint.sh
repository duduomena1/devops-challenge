#!/bin/sh
set -eu

secret_file=/run/secrets/api_token
if [ -r "$secret_file" ]; then
    API_TOKEN=$(cat "$secret_file")
    export API_TOKEN
fi

exec "$@"