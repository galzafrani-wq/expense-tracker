"""Business metrics, exported at /metrics next to the HTTP metrics.

Category is free text typed by users, so using it directly as a Prometheus label
could create unbounded time series (a "cardinality explosion"). We cap the number
of distinct label values per process and group the rest under "other".
"""

import threading

from prometheus_client import Counter

MAX_CATEGORIES = 20
_seen: set[str] = set()
_lock = threading.Lock()

EXPENSES_CREATED = Counter(
    "expenses_created_total", "Number of expenses created", ["category"]
)
EXPENSES_AMOUNT = Counter(
    "expenses_amount_total", "Total amount of expenses created", ["category"]
)
EXPENSES_DELETED = Counter("expenses_deleted_total", "Number of expenses deleted")


def category_label(category: str) -> str:
    label = category.strip().lower()[:30] or "unknown"
    with _lock:
        if label in _seen:
            return label
        if len(_seen) < MAX_CATEGORIES:
            _seen.add(label)
            return label
    return "other"


def record_expense_created(category: str, amount: float) -> None:
    label = category_label(category)
    EXPENSES_CREATED.labels(category=label).inc()
    EXPENSES_AMOUNT.labels(category=label).inc(amount)
