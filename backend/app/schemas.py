from datetime import date

from pydantic import BaseModel, ConfigDict, Field


class ExpenseCreate(BaseModel):
    description: str = Field(min_length=1, max_length=200)
    amount: float = Field(gt=0)
    category: str = Field(min_length=1, max_length=50)
    spent_on: date = Field(default_factory=date.today)


class Expense(ExpenseCreate):
    model_config = ConfigDict(from_attributes=True)
    id: int


class CategorySummary(BaseModel):
    category: str
    total: float
    count: int
