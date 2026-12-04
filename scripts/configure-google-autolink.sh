#!/usr/bin/env bash
# Idempotently provision 'rasa first broker login' authentication flow in Keycloak 26
# so Google logins automatically link to existing Rasa accounts with the same verified email.
set -e

CONTAINER_NAME="${1:-sso-dev-app}"
REALM="${2:-rasa}"
KCADM="docker exec $CONTAINER_NAME /opt/keycloak/bin/kcadm.sh"

FLOW_ALIAS="rasa first broker login"

if ! $KCADM get authentication/flows -r "$REALM" --fields alias --format csv --noquotes 2>/dev/null | grep -Fxq "$FLOW_ALIAS"; then
  echo "==> Creating '$FLOW_ALIAS' authentication flow in realm '$REALM'..."
  $KCADM create authentication/flows -r "$REALM" \
    -s "alias=$FLOW_ALIAS" \
    -s "description=Auto-link verified Google accounts to existing Rasa email accounts" \
    -s "providerId=basic-flow" \
    -s "topLevel=true" \
    -s "builtIn=false" >/dev/null

  # 1. Review profile (only when required attributes such as phone are missing)
  $KCADM create "authentication/flows/rasa%20first%20broker%20login/executions/execution" -r "$REALM" \
    -s "provider=idp-review-user-profile" >/dev/null

  # 2. Subflow: Rasa User Creation or Auto-Link
  $KCADM create "authentication/flows/rasa%20first%20broker%20login/executions/flow" -r "$REALM" \
    -s "alias=Rasa User Creation or Auto-Link" \
    -s "type=basic-flow" >/dev/null

  $KCADM create "authentication/flows/Rasa%20User%20Creation%20or%20Auto-Link/executions/execution" -r "$REALM" \
    -s "provider=idp-create-user-if-unique" >/dev/null

  # 3. Subflow: Rasa Handle Existing Broker Account (detect + auto-link)
  $KCADM create "authentication/flows/Rasa%20User%20Creation%20or%20Auto-Link/executions/flow" -r "$REALM" \
    -s "alias=Rasa Handle Existing Broker Account" \
    -s "type=basic-flow" >/dev/null

  $KCADM create "authentication/flows/Rasa%20Handle%20Existing%20Broker%20Account/executions/execution" -r "$REALM" \
    -s "provider=idp-detect-existing-broker-user" >/dev/null
  $KCADM create "authentication/flows/Rasa%20Handle%20Existing%20Broker%20Account/executions/execution" -r "$REALM" \
    -s "provider=idp-auto-link" >/dev/null

  # Update execution requirements cleanly
  EXECS=$($KCADM get "authentication/flows/rasa%20first%20broker%20login/executions" -r "$REALM" --fields id,providerId,displayName --format csv --noquotes 2>/dev/null || true)
  while IFS=',' read -r EID EPID EDNAME; do
    [ -z "$EID" ] && continue
    if [ "$EPID" = "idp-review-user-profile" ]; then
      $KCADM update "authentication/flows/rasa%20first%20broker%20login/executions" -r "$REALM" -b "{\"id\":\"$EID\",\"requirement\":\"REQUIRED\"}" >/dev/null 2>&1 || true
      $KCADM create "authentication/executions/$EID/config" -r "$REALM" -s "alias=rasa-review-profile-missing" -s 'config."update.profile.on.first.login"=missing' >/dev/null 2>&1 || true
    elif [ "$EDNAME" = "Rasa User Creation or Auto-Link" ]; then
      $KCADM update "authentication/flows/rasa%20first%20broker%20login/executions" -r "$REALM" -b "{\"id\":\"$EID\",\"requirement\":\"REQUIRED\"}" >/dev/null 2>&1 || true
    elif [ "$EPID" = "idp-create-user-if-unique" ] || [ "$EDNAME" = "Rasa Handle Existing Broker Account" ]; then
      $KCADM update "authentication/flows/rasa%20first%20broker%20login/executions" -r "$REALM" -b "{\"id\":\"$EID\",\"requirement\":\"ALTERNATIVE\"}" >/dev/null 2>&1 || true
    elif [ "$EPID" = "idp-detect-existing-broker-user" ] || [ "$EPID" = "idp-auto-link" ]; then
      $KCADM update "authentication/flows/rasa%20first%20broker%20login/executions" -r "$REALM" -b "{\"id\":\"$EID\",\"requirement\":\"REQUIRED\"}" >/dev/null 2>&1 || true
    fi
  done <<< "$EXECS"
fi

# Point Google IdP to 'rasa first broker login'
$KCADM update identity-provider/instances/google -r "$REALM" \
  -s 'firstBrokerLoginFlowAlias=rasa first broker login' \
  -s 'updateProfileFirstLoginMode=missing' \
  -s trustEmail=true >/dev/null 2>&1 || true
