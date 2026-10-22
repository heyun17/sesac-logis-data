CREATE PROCEDURE sp_inventory_replenishment_status(
    IN p_product_id BIGINT,
    IN p_warehouse_id SMALLINT
)
READS SQL DATA
SQL SECURITY INVOKER
BEGIN
    IF p_product_id IS NULL OR p_product_id <= 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'INVALID_PRODUCT_ID';
    END IF;

    IF p_warehouse_id IS NULL OR p_warehouse_id <= 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'INVALID_WAREHOUSE_ID';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM inventory
        WHERE product_id = p_product_id
          AND warehouse_id = p_warehouse_id
    ) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'INVENTORY_NOT_FOUND';
    END IF;

    SELECT
        i.product_id,
        p.sku,
        p.name AS product_name,

        i.warehouse_id,
        w.warehouse_code,
        w.name AS warehouse_name,

        i.quantity_on_hand,

        rp.supplier_id,
        s.supplier_name,
        rp.avg_daily_outbound_qty,
        rp.lead_time_days,
        rp.safety_stock_qty,
        rp.reorder_point_qty,
        rp.target_stock_qty,
        rp.min_order_qty,

        CASE
            WHEN rp.product_id IS NULL THEN 'NO_POLICY'
            WHEN i.quantity_on_hand <= rp.safety_stock_qty THEN 'CRITICAL'
            WHEN i.quantity_on_hand <= rp.reorder_point_qty THEN 'REORDER'
            ELSE 'NORMAL'
        END AS stock_status,

        CASE
            WHEN rp.product_id IS NULL THEN NULL
            WHEN i.quantity_on_hand <= rp.reorder_point_qty THEN
                GREATEST(
                    rp.min_order_qty,
                    rp.target_stock_qty - i.quantity_on_hand
                )
            ELSE 0
        END AS recommended_order_qty,

        i.updated_at

    FROM inventory i

    JOIN products p
      ON p.product_id = i.product_id

    JOIN warehouses w
      ON w.warehouse_id = i.warehouse_id

    LEFT JOIN replenishment_policies rp
      ON rp.product_id = i.product_id
     AND rp.warehouse_id = i.warehouse_id

    LEFT JOIN suppliers s
      ON s.supplier_id = rp.supplier_id

    WHERE i.product_id = p_product_id
      AND i.warehouse_id = p_warehouse_id;
END
