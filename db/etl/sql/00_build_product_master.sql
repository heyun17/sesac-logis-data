SET preserve_insertion_order = false;
SET memory_limit = '8GB';
SET temp_directory = 'D:/logistics-data/curated/tmp';

ATTACH 'D:/logistics-data/raw/tpcds-sf100.db' AS raw (READ_ONLY);


/* ============================================================
   PRODUCT MASTER

   Purpose
   - Keep raw TPC-DS item unchanged.
   - Build one curated row per current logical product.
   - Replace unusable TPC-DS generated product names with
     deterministic, human-readable service names.
   - Recover missing category/class only when evidence is
     deterministic.
   - Preserve current_item_sk / i_item_id so downstream FKs
     and operational facts do not need reconstruction.
   ============================================================ */


DROP TABLE IF EXISTS product_master;


CREATE TABLE product_master AS

WITH name_map(category, product_class, base_name) AS (
    VALUES
    ('Books','arts','Arts Book'),
    ('Books','business','Business Book'),
    ('Books','computers','Computer Book'),
    ('Books','cooking','Cooking Book'),
    ('Books','entertainments','Entertainment Book'),
    ('Books','fiction','Fiction Book'),
    ('Books','history','History Book'),
    ('Books','home repair','Home Repair Book'),
    ('Books','mystery','Mystery Book'),
    ('Books','parenting','Parenting Book'),
    ('Books','reference','Reference Book'),
    ('Books','romance','Romance Book'),
    ('Books','science','Science Book'),
    ('Books','self-help','Self-Help Book'),
    ('Books','sports','Sports Book'),
    ('Books','travel','Travel Book'),

    ('Children','infants','Infant Clothing'),
    ('Children','newborn','Newborn Clothing'),
    ('Children','school-uniforms','School Uniform'),
    ('Children','toddlers','Toddler Clothing'),

    ('Electronics','audio','Audio Equipment'),
    ('Electronics','automotive','Automotive Electronics'),
    ('Electronics','camcorders','Camcorder'),
    ('Electronics','cameras','Camera'),
    ('Electronics','disk drives','Disk Drive'),
    ('Electronics','dvd/vcr players','DVD/VCR Player'),
    ('Electronics','karoke','Karaoke Equipment'),
    ('Electronics','memory','Memory Device'),
    ('Electronics','monitors','Monitor'),
    ('Electronics','musical','Musical Electronics'),
    ('Electronics','personal','Personal Electronics'),
    ('Electronics','portable','Portable Electronics'),
    ('Electronics','scanners','Scanner'),
    ('Electronics','stereo','Stereo System'),
    ('Electronics','televisions','Television'),
    ('Electronics','wireless','Wireless Electronics'),

    ('Home','accent','Home Accent'),
    ('Home','bathroom','Bathroom Product'),
    ('Home','bedding','Bedding'),
    ('Home','blinds/shades','Blind & Shade'),
    ('Home','curtains/drapes','Curtain & Drape'),
    ('Home','decor','Home Decor'),
    ('Home','flatware','Flatware'),
    ('Home','furniture','Furniture'),
    ('Home','glassware','Glassware'),
    ('Home','kids','Kids'' Home Product'),
    ('Home','lighting','Lighting'),
    ('Home','mattresses','Mattress'),
    ('Home','paint','Paint'),
    ('Home','rugs','Rug'),
    ('Home','tables','Table'),
    ('Home','wallpaper','Wallpaper'),

    ('Jewelry','birdal','Bridal Jewelry'),
    ('Jewelry','bracelets','Bracelet'),
    ('Jewelry','consignment','Consignment Jewelry'),
    ('Jewelry','costume','Costume Jewelry'),
    ('Jewelry','custom','Custom Jewelry'),
    ('Jewelry','diamonds','Diamond Jewelry'),
    ('Jewelry','earings','Earrings'),
    ('Jewelry','estate','Estate Jewelry'),
    ('Jewelry','gold','Gold Jewelry'),
    ('Jewelry','jewelry boxes','Jewelry Box'),
    ('Jewelry','loose stones','Loose Stone'),
    ('Jewelry','mens watch','Men''s Watch'),
    ('Jewelry','pendants','Pendant'),
    ('Jewelry','rings','Ring'),
    ('Jewelry','semi-precious','Semi-Precious Jewelry'),
    ('Jewelry','womens watch','Women''s Watch'),

    ('Men','accessories','Men''s Accessory'),
    ('Men','pants','Men''s Pants'),
    ('Men','shirts','Men''s Shirt'),
    ('Men','sports-apparel','Men''s Sports Apparel'),

    ('Music','classical','Classical Music'),
    ('Music','country','Country Music'),
    ('Music','pop','Pop Music'),
    ('Music','rock','Rock Music'),

    ('Shoes','athletic','Athletic Shoes'),
    ('Shoes','kids','Kids'' Shoes'),
    ('Shoes','mens','Men''s Shoes'),
    ('Shoes','womens','Women''s Shoes'),

    ('Sports','archery','Archery Equipment'),
    ('Sports','athletic shoes','Athletic Shoes'),
    ('Sports','baseball','Baseball Equipment'),
    ('Sports','basketball','Basketball Equipment'),
    ('Sports','camping','Camping Equipment'),
    ('Sports','fishing','Fishing Equipment'),
    ('Sports','fitness','Fitness Equipment'),
    ('Sports','football','Football Equipment'),
    ('Sports','golf','Golf Equipment'),
    ('Sports','guns','Sporting Gun'),
    ('Sports','hockey','Hockey Equipment'),
    ('Sports','optics','Sports Optics'),
    ('Sports','outdoor','Outdoor Equipment'),
    ('Sports','pools','Pool Equipment'),
    ('Sports','sailing','Sailing Equipment'),
    ('Sports','tennis','Tennis Equipment'),

    ('Women','dresses','Women''s Dress'),
    ('Women','fragrances','Women''s Fragrance'),
    ('Women','maternity','Maternity Wear'),
    ('Women','swimwear','Women''s Swimwear')
),

current_items AS (
    SELECT
        i_item_sk AS current_item_sk,
        i_item_id,

        NULLIF(TRIM(i_category), '') AS original_category,
        NULLIF(TRIM(i_class), '') AS original_class,

        i_category_id,
        i_class_id,

        i_brand_id,
        i_brand,
        i_manufact_id,
        i_manufact,
        i_current_price,
        i_wholesale_cost

    FROM raw.item

    WHERE i_rec_end_date IS NULL
),

/* category_id -> category is used only when the ID has one
   unambiguous name across the source history. */
category_id_map AS (
    SELECT
        i_category_id,
        MIN(NULLIF(TRIM(i_category), '')) AS category

    FROM raw.item

    WHERE i_category_id IS NOT NULL
      AND NULLIF(TRIM(i_category), '') IS NOT NULL

    GROUP BY i_category_id

    HAVING COUNT(
        DISTINCT NULLIF(TRIM(i_category), '')
    ) = 1
),

step1 AS (
    SELECT
        c.*,

        COALESCE(
            c.original_category,
            cm.category
        ) AS category_1

    FROM current_items c

    LEFT JOIN category_id_map cm
      ON cm.i_category_id = c.i_category_id
),

/* A class can recover its category only when that class belongs
   to exactly one category in the source. */
raw_class_category_map AS (
    SELECT
        NULLIF(TRIM(i_class), '') AS product_class,
        MIN(NULLIF(TRIM(i_category), '')) AS category

    FROM raw.item

    WHERE NULLIF(TRIM(i_category), '') IS NOT NULL
      AND NULLIF(TRIM(i_class), '') IS NOT NULL

    GROUP BY NULLIF(TRIM(i_class), '')

    HAVING COUNT(
        DISTINCT NULLIF(TRIM(i_category), '')
    ) = 1
),

step2 AS (
    SELECT
        s.*,

        COALESCE(
            s.category_1,
            rc.category
        ) AS category_2

    FROM step1 s

    LEFT JOIN raw_class_category_map rc
      ON rc.product_class = s.original_class
),

/* Historical category/class must always come from one coherent
   historical pair. Never recover the two attributes independently
   from unrelated SCD versions. */
history_pairs AS (
    SELECT DISTINCT
        i_item_id,
        NULLIF(TRIM(i_category), '') AS hist_category,
        NULLIF(TRIM(i_class), '') AS hist_class

    FROM raw.item

    WHERE NULLIF(TRIM(i_category), '') IS NOT NULL
      AND NULLIF(TRIM(i_class), '') IS NOT NULL
),

/* Known category + missing class:
   recover only if this logical product has exactly one historical
   class under the same category. */
history_class AS (
    SELECT
        s.current_item_sk,
        MIN(h.hist_class) AS recovered_class

    FROM step2 s

    JOIN history_pairs h
      ON h.i_item_id = s.i_item_id
     AND h.hist_category = s.category_2

    WHERE s.original_class IS NULL
      AND s.category_2 IS NOT NULL

    GROUP BY s.current_item_sk

    HAVING COUNT(DISTINCT h.hist_class) = 1
),

step3 AS (
    SELECT
        s.*,

        COALESCE(
            s.original_class,
            hc.recovered_class
        ) AS class_3

    FROM step2 s

    LEFT JOIN history_class hc
      ON hc.current_item_sk = s.current_item_sk
),

/* Missing both:
   restore a historical pair only when exactly one complete pair
   exists for the logical product. */
history_pair_unique AS (
    SELECT
        s.current_item_sk,
        MIN(h.hist_category) AS recovered_category,
        MIN(h.hist_class) AS recovered_class

    FROM step3 s

    JOIN history_pairs h
      ON h.i_item_id = s.i_item_id

    WHERE s.category_2 IS NULL
      AND s.class_3 IS NULL

    GROUP BY s.current_item_sk

    HAVING COUNT(*) = 1
),

step4 AS (
    SELECT
        s.*,

        COALESCE(
            s.category_2,
            hp.recovered_category
        ) AS category_4,

        COALESCE(
            s.class_3,
            hp.recovered_class
        ) AS class_4

    FROM step3 s

    LEFT JOIN history_pair_unique hp
      ON hp.current_item_sk = s.current_item_sk
),

/* Canonical taxonomy can recover a missing category when a class
   occurs under exactly one canonical category. */
canonical_class_category AS (
    SELECT
        product_class,
        MIN(category) AS category

    FROM name_map

    GROUP BY product_class

    HAVING COUNT(DISTINCT category) = 1
),

step5 AS (
    SELECT
        s.*,

        COALESCE(
            s.category_4,
            cc.category
        ) AS category_5

    FROM step4 s

    LEFT JOIN canonical_class_category cc
      ON cc.product_class = s.class_4
),

/* Remaining source gaps are retained as products so downstream
   inventory/FK coverage is not broken. */
resolved AS (
    SELECT
        *,

        COALESCE(
            category_5,
            'General'
        ) AS final_category,

        CASE
            WHEN class_4 IS NOT NULL
                THEN class_4

            WHEN category_5 IS NOT NULL
                THEN 'general'

            ELSE 'general-merchandise'
        END AS final_class

    FROM step5
),

with_base_name AS (
    SELECT
        r.*,

        COALESCE(
            nm.base_name,

            CASE r.final_category
                WHEN 'Books'
                    THEN 'General Book'
                WHEN 'Children'
                    THEN 'General Children''s Product'
                WHEN 'Electronics'
                    THEN 'General Electronics'
                WHEN 'Home'
                    THEN 'General Home Product'
                WHEN 'Jewelry'
                    THEN 'General Jewelry'
                WHEN 'Men'
                    THEN 'General Men''s Product'
                WHEN 'Music'
                    THEN 'General Music'
                WHEN 'Shoes'
                    THEN 'General Shoes'
                WHEN 'Sports'
                    THEN 'General Sports Equipment'
                WHEN 'Women'
                    THEN 'General Women''s Product'
                ELSE 'General Merchandise'
            END
        ) AS base_name

    FROM resolved r

    LEFT JOIN name_map nm
      ON nm.category = r.final_category
     AND nm.product_class = r.final_class
),

numbered AS (
    SELECT
        *,

        base_name
        || ' '
        || LPAD(
            CAST(
                ROW_NUMBER() OVER (
                    PARTITION BY base_name
                    ORDER BY current_item_sk
                )
                AS VARCHAR
            ),
            4,
            '0'
        ) AS generated_product_name

    FROM with_base_name
)

SELECT
    current_item_sk,
    i_item_id,

    generated_product_name
        AS i_product_name,

    final_category
        AS i_category,

    final_class
        AS i_class,

    i_brand_id,
    i_brand,
    i_manufact_id,
    i_manufact,

    CAST(
        i_current_price
        AS DECIMAL(18,2)
    ) AS i_current_price,

    CAST(
        i_wholesale_cost
        AS DECIMAL(18,2)
    ) AS i_wholesale_cost

FROM numbered

ORDER BY current_item_sk;


CHECKPOINT;


/* ============================================================
   VALIDATION
   ============================================================ */

SELECT
    COUNT(*) AS total_products,

    COUNT(DISTINCT current_item_sk)
        AS distinct_item_sk,

    COUNT(DISTINCT i_item_id)
        AS distinct_item_id,

    COUNT(*) FILTER (
        WHERE i_product_name IS NULL
           OR TRIM(i_product_name) = ''
    ) AS missing_product_name,

    COUNT(*) FILTER (
        WHERE i_category IS NULL
           OR TRIM(i_category) = ''
    ) AS missing_category,

    COUNT(*) FILTER (
        WHERE i_class IS NULL
           OR TRIM(i_class) = ''
    ) AS missing_class,

    COUNT(DISTINCT i_product_name)
        AS distinct_product_names,

    COUNT(*) FILTER (
        WHERE i_class = 'general'
    ) AS general_class_products,

    COUNT(*) FILTER (
        WHERE i_class = 'general-merchandise'
    ) AS general_merchandise_products

FROM product_master;
