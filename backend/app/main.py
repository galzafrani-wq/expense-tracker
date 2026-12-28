from contextlib import asynccontextmanager
from typing import Annotated

from fastapi import Depends, FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from prometheus_fastapi_instrumentator import Instrumentator
from sqlalchemy import func, select, text
from sqlalchemy.orm import Session

from . import models, schemas
from .database import Base, engine, get_db
from .metrics import EXPENSES_DELETED, record_expense_created

DbSession = Annotated[Session, Depends(get_db)]


@asynccontextmanager
async def lifespan(_app: FastAPI):
    # Create the tables on startup (a migration tool such as Alembic would replace this)
    Base.metadata.create_all(bind=engine)
    yield


app = FastAPI(title="Expense Tracker API", version="0.1.0", lifespan=lifespan)

app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])

# Exposes Prometheus metrics at /metrics: HTTP metrics + business metrics (app/metrics.py)
Instrumentator().instrument(app).expose(app)


@app.get("/health")
def health(db: DbSession):
    """Liveness/readiness probe for Docker and Kubernetes."""
    db.execute(text("SELECT 1"))
    return {"status": "ok"}


@app.get("/api/expenses", response_model=list[schemas.Expense])
def list_expenses(db: DbSession, category: str | None = None):
    query = select(models.Expense).order_by(models.Expense.spent_on.desc())
    if category:
        query = query.where(models.Expense.category == category)
    return db.scalars(query).all()


@app.post("/api/expenses", response_model=schemas.Expense, status_code=201)
def create_expense(expense: schemas.ExpenseCreate, db: DbSession):
    db_expense = models.Expense(**expense.model_dump())
    db.add(db_expense)
    db.commit()
    db.refresh(db_expense)
    record_expense_created(expense.category, expense.amount)
    return db_expense


@app.delete("/api/expenses/{expense_id}", status_code=204)
def delete_expense(expense_id: int, db: DbSession):
    expense = db.get(models.Expense, expense_id)
    if expense is None:
        raise HTTPException(status_code=404, detail="Expense not found")
    db.delete(expense)
    db.commit()
    EXPENSES_DELETED.inc()


@app.get("/api/summary", response_model=list[schemas.CategorySummary])
def summary(db: DbSession):
    rows = db.execute(
        select(
            models.Expense.category,
            func.sum(models.Expense.amount),
            func.count(models.Expense.id),
        ).group_by(models.Expense.category)
    ).all()
    return [schemas.CategorySummary(category=c, total=float(t), count=n) for c, t, n in rows]

import json, re
