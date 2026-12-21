"""SQS consumer: idempotent DynamoDB writes and partial batch retries."""
import json
import logging
import os

import boto3
from botocore.exceptions import ClientError

log = logging.getLogger()
log.setLevel(logging.INFO)
table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


def lambda_handler(event, context):
    failures = []
    for record in event.get("Records", []):
        try:
            order = json.loads(record["body"])
            table.put_item(Item=order, ConditionExpression="attribute_not_exists(booking_id)")
            log.info("Confirmed booking %s", order["booking_id"])
        except ClientError as exc:
            if exc.response.get("Error", {}).get("Code") == "ConditionalCheckFailedException":
                log.info("Duplicate delivery ignored: %s", record["messageId"])
                continue
            log.error("DynamoDB write failed: %s", exc.response.get("Error", {}).get("Code"))
            failures.append({"itemIdentifier": record["messageId"]})
        except Exception:
            log.exception("Order processing failed: %s", record.get("messageId"))
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
