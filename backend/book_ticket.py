"""HTTP API: validate, enqueue, inspect metrics and protected admin scan."""
import base64
import binascii
import hmac
import json
import logging
import os
import re
import time
import uuid
from datetime import datetime, timedelta, timezone
from decimal import Decimal

import boto3
from botocore.exceptions import ClientError

log = logging.getLogger()
log.setLevel(logging.INFO)
sqs = boto3.client("sqs")
cw = boto3.client("cloudwatch")
table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
QUEUE = os.environ["QUEUE_URL"]
PRICES = {"General": 499, "VIP": 999, "VVIP": 1999}
# ElastiCache-ready: per-execution-environment TTL cache, not shared or durable.
_cache = {"expires": 0, "data": None}


def encode(obj):
    if isinstance(obj, Decimal):
        return int(obj) if obj == obj.to_integral_value() else float(obj)
    raise TypeError(type(obj).__name__)


def response(status, data):
    # API Gateway HTTP API injects the configured CORS headers.
    return {"statusCode": status, "headers": {"content-type": "application/json", "cache-control": "no-store"},
            "body": json.dumps(data, default=encode)}


def book(event):
    raw = event.get("body") or "{}"
    if event.get("isBase64Encoded"):
        raw = base64.b64decode(raw, validate=True).decode("utf-8")
    if len(raw) > 4096:
        return response(413, {"error": "Booking payload too large"})
    data = json.loads(raw)
    if not isinstance(data, dict):
        raise ValueError("Expected JSON object")
    name = data.get("name")
    email = data.get("email")
    ticket = data.get("ticket_type")
    qty = data.get("quantity")
    if not isinstance(name, str) or not 1 <= len(name.strip()) <= 80:
        raise ValueError("Name must contain 1–80 characters")
    if not isinstance(email, str) or len(email) > 120 or not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email):
        raise ValueError("Invalid email address")
    if not isinstance(ticket, str) or ticket not in PRICES:
        raise ValueError("Invalid ticket type")
    if type(qty) is not int or not 1 <= qty <= 10:
        raise ValueError("Quantity must be an integer from 1 to 10")
    order = {"booking_id": str(uuid.uuid4()), "name": name.strip(), "email": email.strip(),
             "ticket_type": ticket, "quantity": qty, "total_inr": PRICES[ticket] * qty,
             "created_at": datetime.now(timezone.utc).isoformat(), "status": "CONFIRMED"}
    sqs.send_message(QueueUrl=QUEUE, MessageBody=json.dumps(order))
    log.info("Queued booking %s", order["booking_id"])
    return response(202, {"message": "Booking Queued", "booking_id": order["booking_id"], "status": "QUEUED"})


def bookings(event):
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    token = headers.get("x-admin-token", "")
    if not isinstance(token, str) or not hmac.compare_digest(token.encode(), os.environ["ADMIN_TOKEN"].encode()):
        return response(401, {"error": "Invalid admin token"})
    params = event.get("queryStringParameters") or {}
    kwargs = {"Limit": 50}
    if params.get("cursor"):
        cursor = str(uuid.UUID(params["cursor"]))
        kwargs["ExclusiveStartKey"] = {"booking_id": cursor}
    page = table.scan(**kwargs)
    rows = sorted(page.get("Items", []), key=lambda row: row.get("created_at", ""), reverse=True)
    return response(200, {"bookings": rows, "next_cursor": page.get("LastEvaluatedKey", {}).get("booking_id")})


def metric(namespace, name, dimension, value, start, end):
    result = cw.get_metric_statistics(Namespace=namespace, MetricName=name,
        Dimensions=[{"Name": dimension, "Value": value}], StartTime=start, EndTime=end,
        Period=60, Statistics=["Sum"])
    return {p["Timestamp"]: p["Sum"] for p in result.get("Datapoints", [])}


def metrics(context):
    if time.monotonic() < _cache["expires"] and _cache["data"] is not None:
        return response(200, _cache["data"])
    attrs = sqs.get_queue_attributes(QueueUrl=QUEUE, AttributeNames=["ApproximateNumberOfMessages", "ApproximateNumberOfMessagesNotVisible"])["Attributes"]
    end = datetime.now(timezone.utc).replace(second=0, microsecond=0)
    # CloudWatch publishing is delayed; choose a completed minute two minutes back.
    target = end - timedelta(minutes=2)
    stop = target + timedelta(minutes=1)
    counts = metric("AWS/ApiGateway", "Count", "ApiId", os.environ["API_ID"], target, stop)
    api = metric("AWS/Lambda", "Invocations", "FunctionName", context.function_name, target, stop)
    worker = metric("AWS/Lambda", "Invocations", "FunctionName", os.environ["WORKER_NAME"], target, stop)
    data = {"requests_per_sec": round(counts[target] / 60, 2) if target in counts else None,
            "queue_length": int(attrs.get("ApproximateNumberOfMessages", 0)),
            "in_flight": int(attrs.get("ApproximateNumberOfMessagesNotVisible", 0)),
            "lambda_invocations": int(api.get(target, 0) + worker.get(target, 0)) if target in api or target in worker else None,
            "metric_minute": target.isoformat(), "queue_observed_at": datetime.now(timezone.utc).isoformat()}
    _cache.update(expires=time.monotonic() + 20, data=data)
    return response(200, data)


def lambda_handler(event, context):
    try:
        route = event.get("routeKey")
        if route == "POST /book":
            return book(event)
        if route == "GET /bookings":
            return bookings(event)
        if route == "GET /metrics":
            return metrics(context)
        return response(404, {"error": "Route not found"})
    except (ValueError, TypeError, binascii.Error) as exc:
        return response(400, {"error": str(exc) if isinstance(exc, ValueError) and not isinstance(exc, json.JSONDecodeError) else "Invalid request"})
    except ClientError as exc:
        log.error("AWS operation failed: %s", exc.response.get("Error", {}).get("Code", "Unknown"))
        return response(503, {"error": "AWS service temporarily unavailable; check logs"})
    except Exception:
        log.exception("Unexpected API failure")
        return response(500, {"error": "Internal server error"})
