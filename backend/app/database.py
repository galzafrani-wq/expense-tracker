import os

from sqlalchemy import URL, create_engine
from sqlalchemy.orm import DeclarativeBase, sessionmaker


def database_url() -> str | URL:
    """Where the database is.

    DATABASE_URL wins if set (docker-compose, tests). Otherwise the connection is built
    from separate DB_* variables (Kubernetes). Building it with URL.create escapes the
    password, which matters for generated passwords (e.g. Amazon RDS) that can contain
    characters such as ':', '#' or '%'.
    """
    if url := os.getenv("DATABASE_URL"):
        return url
    query = {"sslmode": os.environ["DB_SSLMODE"]} if os.getenv("DB_SSLMODE") else {}
    return URL.create(
        "postgresql+psycopg",
        username=os.getenv("DB_USER", "expenses"),
        password=os.getenv("DB_PASSWORD", "expenses"),
        host=os.getenv("DB_HOST", "localhost"),
        port=int(os.getenv("DB_PORT", "5432")),
        database=os.getenv("DB_NAME", "expenses"),
        query=query,
    )


DATABASE_URL = database_url()
_is_sqlite = str(DATABASE_URL).startswith("sqlite")
connect_args = {"check_same_thread": False} if _is_sqlite else {}
engine = create_engine(DATABASE_URL, connect_args=connect_args, pool_pre_ping=True)
SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False)


class Base(DeclarativeBase):
    pass


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
