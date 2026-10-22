-- ============================================================
-- SESAC Logistics - Schema v2
-- Target: MySQL 8.4 / InnoDB
-- Data model: db/docs/schema-v2-erd.md
-- Data baseline: Data Freeze v1
-- ============================================================

SET NAMES utf8mb4;
SET FOREIGN_KEY_CHECKS = 0;

DROP TABLE IF EXISTS stock_movements;
DROP TABLE IF EXISTS inbound_receipt_lines;
DROP TABLE IF EXISTS inbound_receipts;
DROP TABLE IF EXISTS purchase_order_lines;
DROP TABLE IF EXISTS purchase_orders;
DROP TABLE IF EXISTS sales_returns;
DROP TABLE IF EXISTS sales_order_lines;
DROP TABLE IF EXISTS sales_orders;
DROP TABLE IF EXISTS product_warehouse_metrics;
DROP TABLE IF EXISTS replenishment_policies;
DROP TABLE IF EXISTS inventory;
DROP TABLE IF EXISTS product_suppliers;
DROP TABLE IF EXISTS suppliers;
DROP TABLE IF EXISTS warehouses;
DROP TABLE IF EXISTS products;

SET FOREIGN_KEY_CHECKS = 1;


-- ============================================================
-- 1. MASTER
-- ============================================================

CREATE TABLE products (
    product_id BIGINT NOT NULL AUTO_INCREMENT,

    source_item_sk BIGINT NOT NULL,
    source_item_id VARCHAR(32) NOT NULL,

    sku VARCHAR(32) NOT NULL,
    name VARCHAR(150) NOT NULL,

    category VARCHAR(80),
    product_class VARCHAR(100),

    current_price DECIMAL(18,2),

    is_active BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP,

    PRIMARY KEY (product_id),

    CONSTRAINT uq_products_source_item_sk
        UNIQUE (source_item_sk),

    CONSTRAINT uq_products_source_item_id
        UNIQUE (source_item_id),

    CONSTRAINT uq_products_sku
        UNIQUE (sku),

    CONSTRAINT chk_products_current_price
        CHECK (
            current_price IS NULL
            OR current_price >= 0
        )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE warehouses (
    warehouse_id SMALLINT NOT NULL,

    source_warehouse_sk BIGINT NOT NULL,
    source_warehouse_id VARCHAR(32) NOT NULL,

    warehouse_code VARCHAR(20) NOT NULL,
    name VARCHAR(120) NOT NULL,

    city VARCHAR(100),
    state CHAR(2),
    zip_code VARCHAR(20),
    country VARCHAR(100),

    is_active BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP,

    PRIMARY KEY (warehouse_id),

    CONSTRAINT uq_warehouses_source_sk
        UNIQUE (source_warehouse_sk),

    CONSTRAINT uq_warehouses_source_id
        UNIQUE (source_warehouse_id),

    CONSTRAINT uq_warehouses_code
        UNIQUE (warehouse_code)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE suppliers (
    supplier_id INT NOT NULL,

    supplier_code VARCHAR(32) NOT NULL,
    supplier_name VARCHAR(120) NOT NULL,

    source_manufacturer_id INT,

    provenance VARCHAR(64) NOT NULL,

    PRIMARY KEY (supplier_id),

    CONSTRAINT uq_suppliers_code
        UNIQUE (supplier_code),

    CONSTRAINT uq_suppliers_source_manufacturer
        UNIQUE (source_manufacturer_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE product_suppliers (
    product_id BIGINT NOT NULL,
    supplier_id INT NOT NULL,

    procurement_unit_cost DECIMAL(18,2) NOT NULL,

    supplier_assignment_basis VARCHAR(64) NOT NULL,
    cost_basis_source VARCHAR(64) NOT NULL,

    fallback_observation_count BIGINT,

    supplier_provenance VARCHAR(64) NOT NULL,
    cost_provenance VARCHAR(64) NOT NULL,

    PRIMARY KEY (
        product_id,
        supplier_id
    ),

    CONSTRAINT fk_product_suppliers_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_product_suppliers_supplier
        FOREIGN KEY (supplier_id)
        REFERENCES suppliers(supplier_id),

    CONSTRAINT chk_product_suppliers_cost
        CHECK (procurement_unit_cost > 0),

    CONSTRAINT chk_product_suppliers_fallback_count
        CHECK (
            fallback_observation_count IS NULL
            OR fallback_observation_count >= 0
        )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


-- ============================================================
-- 2. INVENTORY / SERVING
-- ============================================================

CREATE TABLE inventory (
    product_id BIGINT NOT NULL,
    warehouse_id SMALLINT NOT NULL,

    quantity_on_hand BIGINT NOT NULL,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP,

    PRIMARY KEY (
        product_id,
        warehouse_id
    ),

    CONSTRAINT fk_inventory_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_inventory_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT chk_inventory_nonnegative
        CHECK (quantity_on_hand >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE replenishment_policies (
    product_id BIGINT NOT NULL,
    warehouse_id SMALLINT NOT NULL,

    supplier_id INT NOT NULL,

    procurement_unit_cost DECIMAL(18,2) NOT NULL,
    avg_daily_outbound_qty DECIMAL(18,6) NOT NULL,

    lead_time_days INT NOT NULL,
    review_period_days INT NOT NULL,
    safety_days INT NOT NULL,

    safety_stock_qty BIGINT NOT NULL,
    reorder_point_qty BIGINT NOT NULL,
    target_stock_qty BIGINT NOT NULL,
    min_order_qty BIGINT NOT NULL,

    demand_basis VARCHAR(64) NOT NULL,

    policy_version VARCHAR(40)
        NOT NULL DEFAULT 'DATA_FREEZE_V1',

    provenance VARCHAR(64) NOT NULL,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP,

    PRIMARY KEY (
        product_id,
        warehouse_id
    ),

    CONSTRAINT fk_replenishment_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_replenishment_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT fk_replenishment_product_supplier
        FOREIGN KEY (
            product_id,
            supplier_id
        )
        REFERENCES product_suppliers (
            product_id,
            supplier_id
        ),

    CONSTRAINT chk_replenishment_cost
        CHECK (procurement_unit_cost > 0),

    CONSTRAINT chk_replenishment_avg_daily
        CHECK (avg_daily_outbound_qty >= 0),

    CONSTRAINT chk_replenishment_lead_time
        CHECK (lead_time_days BETWEEN 3 AND 10),

    CONSTRAINT chk_replenishment_review_period
        CHECK (review_period_days > 0),

    CONSTRAINT chk_replenishment_safety_days
        CHECK (safety_days > 0),

    CONSTRAINT chk_replenishment_safety
        CHECK (safety_stock_qty >= 0),

    CONSTRAINT chk_replenishment_reorder
        CHECK (
            reorder_point_qty >= safety_stock_qty
        ),

    CONSTRAINT chk_replenishment_target
        CHECK (
            target_stock_qty >= reorder_point_qty
        ),

    CONSTRAINT chk_replenishment_moq
        CHECK (min_order_qty > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE product_warehouse_metrics (
    product_id BIGINT NOT NULL,
    warehouse_id SMALLINT NOT NULL,

    outbound_line_count BIGINT NOT NULL DEFAULT 0,
    total_outbound_qty BIGINT NOT NULL DEFAULT 0,

    active_ship_days BIGINT NOT NULL DEFAULT 0,

    avg_daily_outbound_qty DECIMAL(18,6)
        NOT NULL DEFAULT 0,

    total_return_qty BIGINT NOT NULL DEFAULT 0,

    return_rate DECIMAL(18,6),

    horizon_days BIGINT NOT NULL DEFAULT 0,

    calculated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    PRIMARY KEY (
        product_id,
        warehouse_id
    ),

    CONSTRAINT fk_metrics_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_metrics_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT chk_metrics_outbound_lines
        CHECK (outbound_line_count >= 0),

    CONSTRAINT chk_metrics_outbound_qty
        CHECK (total_outbound_qty >= 0),

    CONSTRAINT chk_metrics_active_days
        CHECK (active_ship_days >= 0),

    CONSTRAINT chk_metrics_return_qty
        CHECK (total_return_qty >= 0),

    CONSTRAINT chk_metrics_return_rate
        CHECK (
            return_rate IS NULL
            OR return_rate BETWEEN 0 AND 1
        ),

    CONSTRAINT chk_metrics_horizon
        CHECK (horizon_days >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


-- ============================================================
-- 3. SALES / RETURNS
-- ============================================================

CREATE TABLE sales_orders (
    sales_order_id BIGINT NOT NULL AUTO_INCREMENT,

    source_channel VARCHAR(20) NOT NULL,
    source_order_number BIGINT NOT NULL,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    PRIMARY KEY (sales_order_id),

    CONSTRAINT uq_sales_orders_source
        UNIQUE (
            source_channel,
            source_order_number
        ),

    CONSTRAINT chk_sales_orders_channel
        CHECK (
            source_channel IN (
                'CATALOG',
                'WEB'
            )
        )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE sales_order_lines (
    sales_order_line_id BIGINT NOT NULL AUTO_INCREMENT,

    sales_order_id BIGINT NOT NULL,

    product_id BIGINT NOT NULL,
    warehouse_id SMALLINT NOT NULL,

    source_item_sk BIGINT NOT NULL,

    sold_date DATE NOT NULL,
    ship_date DATE NOT NULL,

    quantity BIGINT NOT NULL,

    sold_date_provenance VARCHAR(64) NOT NULL,
    ship_date_provenance VARCHAR(64) NOT NULL,
    warehouse_provenance VARCHAR(64) NOT NULL,
    quantity_provenance VARCHAR(64) NOT NULL,

    PRIMARY KEY (sales_order_line_id),

    CONSTRAINT uq_sales_order_lines_source
        UNIQUE (
            sales_order_id,
            source_item_sk
        ),

    CONSTRAINT fk_sales_lines_order
        FOREIGN KEY (sales_order_id)
        REFERENCES sales_orders(sales_order_id),

    CONSTRAINT fk_sales_lines_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_sales_lines_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT chk_sales_lines_quantity
        CHECK (quantity > 0),

    CONSTRAINT chk_sales_lines_dates
        CHECK (ship_date >= sold_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE sales_returns (
    sales_return_id BIGINT NOT NULL AUTO_INCREMENT,

    sales_order_line_id BIGINT NOT NULL,
    warehouse_id SMALLINT NOT NULL,

    return_date DATE NOT NULL,
    return_quantity BIGINT NOT NULL,

    source_reason_sk BIGINT,
    return_reason VARCHAR(255),

    return_date_provenance VARCHAR(64) NOT NULL,
    warehouse_provenance VARCHAR(64) NOT NULL,
    quantity_provenance VARCHAR(64) NOT NULL,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    PRIMARY KEY (sales_return_id),

    CONSTRAINT fk_sales_returns_line
        FOREIGN KEY (sales_order_line_id)
        REFERENCES sales_order_lines(sales_order_line_id),

    CONSTRAINT fk_sales_returns_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT chk_sales_returns_quantity
        CHECK (return_quantity > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


-- ============================================================
-- 4. PROCUREMENT / RECEIVING
-- ============================================================

CREATE TABLE purchase_orders (
    po_id BIGINT NOT NULL AUTO_INCREMENT,

    supplier_id INT NOT NULL,
    warehouse_id SMALLINT NOT NULL,

    po_date DATE NOT NULL,

    line_count BIGINT NOT NULL DEFAULT 0,
    total_order_qty BIGINT NOT NULL DEFAULT 0,
    total_order_amount DECIMAL(20,2) NOT NULL DEFAULT 0,

    status VARCHAR(30) NOT NULL,

    provenance VARCHAR(64) NOT NULL,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP
        ON UPDATE CURRENT_TIMESTAMP,

    PRIMARY KEY (po_id),

    CONSTRAINT fk_purchase_orders_supplier
        FOREIGN KEY (supplier_id)
        REFERENCES suppliers(supplier_id),

    CONSTRAINT fk_purchase_orders_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT chk_purchase_orders_line_count
        CHECK (line_count >= 0),

    CONSTRAINT chk_purchase_orders_total_qty
        CHECK (total_order_qty >= 0),

    CONSTRAINT chk_purchase_orders_amount
        CHECK (total_order_amount >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE purchase_order_lines (
    po_line_id BIGINT NOT NULL AUTO_INCREMENT,

    po_id BIGINT NOT NULL,
    product_id BIGINT NOT NULL,

    expected_receipt_date DATE NOT NULL,

    ordered_quantity BIGINT NOT NULL,

    procurement_unit_cost DECIMAL(18,2) NOT NULL,
    line_amount DECIMAL(20,2) NOT NULL,

    policy_version VARCHAR(40)
        NOT NULL DEFAULT 'DATA_FREEZE_V1',

    provenance VARCHAR(64) NOT NULL,

    PRIMARY KEY (po_line_id),

    CONSTRAINT fk_purchase_order_lines_po
        FOREIGN KEY (po_id)
        REFERENCES purchase_orders(po_id),

    CONSTRAINT fk_purchase_order_lines_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT chk_purchase_order_lines_qty
        CHECK (ordered_quantity > 0),

    CONSTRAINT chk_purchase_order_lines_cost
        CHECK (procurement_unit_cost > 0),

    CONSTRAINT chk_purchase_order_lines_amount
        CHECK (line_amount >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE inbound_receipts (
    receipt_id BIGINT NOT NULL AUTO_INCREMENT,

    po_id BIGINT NOT NULL,

    receipt_date DATE NOT NULL,

    line_count BIGINT NOT NULL DEFAULT 0,
    total_received_qty BIGINT NOT NULL DEFAULT 0,

    status VARCHAR(30) NOT NULL,

    provenance VARCHAR(64) NOT NULL,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    PRIMARY KEY (receipt_id),

    CONSTRAINT fk_inbound_receipts_po
        FOREIGN KEY (po_id)
        REFERENCES purchase_orders(po_id),

    CONSTRAINT chk_inbound_receipts_line_count
        CHECK (line_count >= 0),

    CONSTRAINT chk_inbound_receipts_total_qty
        CHECK (total_received_qty >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


CREATE TABLE inbound_receipt_lines (
    receipt_line_id BIGINT NOT NULL AUTO_INCREMENT,

    receipt_id BIGINT NOT NULL,
    po_line_id BIGINT NOT NULL,

    received_quantity BIGINT NOT NULL,

    procurement_unit_cost DECIMAL(18,2) NOT NULL,
    line_amount DECIMAL(20,2) NOT NULL,

    provenance VARCHAR(64) NOT NULL,

    PRIMARY KEY (receipt_line_id),

    CONSTRAINT fk_receipt_lines_receipt
        FOREIGN KEY (receipt_id)
        REFERENCES inbound_receipts(receipt_id),

    CONSTRAINT fk_receipt_lines_po_line
        FOREIGN KEY (po_line_id)
        REFERENCES purchase_order_lines(po_line_id),

    CONSTRAINT chk_receipt_lines_qty
        CHECK (received_quantity > 0),

    CONSTRAINT chk_receipt_lines_cost
        CHECK (procurement_unit_cost > 0),

    CONSTRAINT chk_receipt_lines_amount
        CHECK (line_amount >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


-- ============================================================
-- 5. STOCK MOVEMENT LEDGER
-- ============================================================

CREATE TABLE stock_movements (
    movement_id BIGINT NOT NULL AUTO_INCREMENT,

    product_id BIGINT NOT NULL,
    warehouse_id SMALLINT NOT NULL,

    movement_date DATE NOT NULL,
    event_order INT NOT NULL DEFAULT 0,

    movement_type VARCHAR(30) NOT NULL,

    quantity BIGINT NOT NULL,
    quantity_delta BIGINT NOT NULL,

    before_quantity BIGINT,
    after_quantity BIGINT,

    sales_order_line_id BIGINT,
    sales_return_id BIGINT,
    inbound_receipt_line_id BIGINT,

    source_channel VARCHAR(20),
    source_order_number BIGINT,
    source_item_sk BIGINT,

    reference_type VARCHAR(40),
    reference_id VARCHAR(64),

    reason VARCHAR(255),

    provenance VARCHAR(64) NOT NULL,

    created_at TIMESTAMP
        NOT NULL DEFAULT CURRENT_TIMESTAMP,

    PRIMARY KEY (movement_id),

    CONSTRAINT fk_stock_movements_product
        FOREIGN KEY (product_id)
        REFERENCES products(product_id),

    CONSTRAINT fk_stock_movements_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES warehouses(warehouse_id),

    CONSTRAINT fk_stock_movements_sales_line
        FOREIGN KEY (sales_order_line_id)
        REFERENCES sales_order_lines(sales_order_line_id),

    CONSTRAINT fk_stock_movements_sales_return
        FOREIGN KEY (sales_return_id)
        REFERENCES sales_returns(sales_return_id),

    CONSTRAINT fk_stock_movements_receipt_line
        FOREIGN KEY (inbound_receipt_line_id)
        REFERENCES inbound_receipt_lines(receipt_line_id),

    CONSTRAINT chk_stock_movements_type
        CHECK (
            movement_type IN (
                'OPENING_BALANCE',
                'OUT',
                'RETURN_IN',
                'PURCHASE_IN',
                'ADJUST'
            )
        ),

    CONSTRAINT chk_stock_movements_quantity
        CHECK (quantity >= 0),

    CONSTRAINT chk_stock_movements_delta
        CHECK (
            (
                movement_type = 'OPENING_BALANCE'
                AND quantity_delta >= 0
            )
            OR (
                movement_type = 'OUT'
                AND quantity_delta < 0
            )
            OR (
                movement_type IN (
                    'RETURN_IN',
                    'PURCHASE_IN'
                )
                AND quantity_delta > 0
            )
            OR (
                movement_type = 'ADJUST'
                AND quantity_delta <> 0
            )
        ),

    CONSTRAINT chk_stock_movements_abs_quantity
        CHECK (
            quantity = ABS(quantity_delta)
        ),

    CONSTRAINT chk_stock_movements_before
        CHECK (
            before_quantity IS NULL
            OR before_quantity >= 0
        ),

    CONSTRAINT chk_stock_movements_after
        CHECK (
            after_quantity IS NULL
            OR after_quantity >= 0
        ),

    CONSTRAINT chk_stock_movements_live_balance
        CHECK (
            (
                before_quantity IS NULL
                AND after_quantity IS NULL
            )
            OR (
                before_quantity IS NOT NULL
                AND after_quantity IS NOT NULL
                AND after_quantity
                    = before_quantity + quantity_delta
            )
        ),

    CONSTRAINT chk_stock_movements_evidence
        CHECK (
            (
                movement_type = 'OUT'
                AND sales_order_line_id IS NOT NULL
                AND sales_return_id IS NULL
                AND inbound_receipt_line_id IS NULL
            )
            OR (
                movement_type = 'RETURN_IN'
                AND sales_order_line_id IS NULL
                AND sales_return_id IS NOT NULL
                AND inbound_receipt_line_id IS NULL
            )
            OR (
                movement_type = 'PURCHASE_IN'
                AND sales_order_line_id IS NULL
                AND sales_return_id IS NULL
                AND inbound_receipt_line_id IS NOT NULL
            )
            OR (
                movement_type = 'OPENING_BALANCE'
                AND sales_order_line_id IS NULL
                AND sales_return_id IS NULL
                AND inbound_receipt_line_id IS NULL
            )
            OR (
                movement_type = 'ADJUST'
                AND sales_order_line_id IS NULL
                AND sales_return_id IS NULL
                AND inbound_receipt_line_id IS NULL
                AND reason IS NOT NULL
                AND TRIM(reason) <> ''
            )
        )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;


-- ============================================================
-- 6. QUERY INDEXES
-- ============================================================

CREATE INDEX idx_products_name
    ON products(name);

CREATE INDEX idx_products_category
    ON products(category);


CREATE INDEX idx_product_suppliers_supplier
    ON product_suppliers(supplier_id);


CREATE INDEX idx_inventory_warehouse
    ON inventory(warehouse_id);


CREATE INDEX idx_replenishment_warehouse
    ON replenishment_policies(warehouse_id);

CREATE INDEX idx_replenishment_supplier
    ON replenishment_policies(supplier_id);


CREATE INDEX idx_metrics_warehouse
    ON product_warehouse_metrics(warehouse_id);


CREATE INDEX idx_sales_lines_product_warehouse
    ON sales_order_lines(
        product_id,
        warehouse_id
    );

CREATE INDEX idx_sales_lines_ship_date
    ON sales_order_lines(ship_date);


CREATE INDEX idx_sales_returns_date
    ON sales_returns(return_date);

CREATE INDEX idx_sales_returns_warehouse
    ON sales_returns(warehouse_id);


CREATE INDEX idx_purchase_orders_supplier_date
    ON purchase_orders(
        supplier_id,
        po_date
    );

CREATE INDEX idx_purchase_orders_warehouse_date
    ON purchase_orders(
        warehouse_id,
        po_date
    );

CREATE INDEX idx_purchase_orders_status
    ON purchase_orders(status);


CREATE INDEX idx_purchase_order_lines_product
    ON purchase_order_lines(product_id);

CREATE INDEX idx_purchase_order_lines_expected_date
    ON purchase_order_lines(expected_receipt_date);


CREATE INDEX idx_inbound_receipts_date
    ON inbound_receipts(receipt_date);

CREATE INDEX idx_inbound_receipts_status
    ON inbound_receipts(status);


CREATE INDEX idx_stock_movements_product_warehouse_date
    ON stock_movements(
        product_id,
        warehouse_id,
        movement_date,
        movement_id
    );

CREATE INDEX idx_stock_movements_date_type
    ON stock_movements(
        movement_date,
        movement_type
    );

CREATE INDEX idx_stock_movements_source
    ON stock_movements(
        source_channel,
        source_order_number,
        source_item_sk
    );

CREATE INDEX idx_stock_movements_reference
    ON stock_movements(
        reference_type,
        reference_id
    );
