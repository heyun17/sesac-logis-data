from pathlib import Path

from db.scripts.db_connection import get_connection


PROCEDURES = [
    "sp_inventory_replenishment_status",
]


def install() -> None:
    procedure_dir = (
        Path(__file__).resolve().parents[1]
        / "schema"
        / "procedures"
    )

    connection = get_connection()
    cursor = connection.cursor()

    try:
        for name in PROCEDURES:
            sql_path = procedure_dir / f"{name}.sql"
            sql = sql_path.read_text(encoding="utf-8-sig")

            cursor.execute(f"DROP PROCEDURE IF EXISTS {name}")
            cursor.execute(sql)

            print(f"installed: {name}")

        connection.commit()

    except Exception:
        connection.rollback()
        raise

    finally:
        cursor.close()
        connection.close()


if __name__ == "__main__":
    install()
