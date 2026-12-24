#!/bin/sh
# Runs inside the amazon/aws-cli init container on the Compose network.
# Creates the Stripe PK/SK table if it is missing. Never deletes or recreates it.
set -eu

table="${DYNAMODB_MAIN_TABLE_NAME:-heffshop-stripe-main}"
endpoint="${AWS_ENDPOINT_URL:-http://dynamodb:8000}"

if aws dynamodb describe-table --table-name "$table" --endpoint-url "$endpoint" >/dev/null 2>&1; then
  echo "DynamoDB table ${table} already exists"
  exit 0
fi

aws dynamodb create-table \
  --table-name "$table" \
  --attribute-definitions AttributeName=PK,AttributeType=S AttributeName=SK,AttributeType=S \
  --key-schema AttributeName=PK,KeyType=HASH AttributeName=SK,KeyType=RANGE \
  --provisioned-throughput ReadCapacityUnits=5,WriteCapacityUnits=5 \
  --endpoint-url "$endpoint" >/dev/null

echo "Created DynamoDB table ${table}"
