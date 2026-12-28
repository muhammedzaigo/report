-- inventory_items + inventory_item_detail_and_variants combined.
-- One row per detail/variant: an item with is_variant = true has several rows,
-- a normal item has one. Items with no detail row still appear once (variant_* NULL).
-- Bundle components are aggregated per item into `bundle_products`.
CREATE MATERIALIZED VIEW public.mv_inventory_items AS
SELECT
    COALESCE(v.id, i.id) AS row_id,   -- unique per row (variant id, or item id when no variant)

    /* ITEM */
    i.id,
    i.item_name,
    i.item_type,
    i.item_category,
    i.show_bundle_item_in_transactions,
    i.allocate_item,

    i.location_id,
    loc.name AS primary_location_name,

    /* VARIANT / DETAIL */
    v.id AS variant_row_id,
    v.is_variant,
    v.variant_id,
    v.sku,
    v.description,
    v.initial_stock_qty,
    v.stock_qty,
    v.minimum_stock_qty,
    (v.stock_qty <= v.minimum_stock_qty) AS is_low_stock,
    v.unit_cost,
    v.selling_price,
    v.qr_code,
    v.generate_qr_code,
    v.tax_id,
    v.hsn_code,
    v.base_uom_id,
    v.initial_warehouse_id,
    v.initial_truck_id,
    COALESCE(tags_agg.tags, ARRAY[]::text[]) AS tags,
    COALESCE(barcodes_agg.barcodes, ARRAY[]::text[]) AS barcodes,

    /* BUNDLE PRODUCTS */
    COALESCE(b.bundle_product_count, 0) AS bundle_product_count,
    COALESCE(b.bundle_total_cost, 0) AS bundle_total_cost,
    COALESCE(b.bundle_total_selling_price, 0) AS bundle_total_selling_price,
    COALESCE(b.bundle_products, '[]'::jsonb) AS bundle_products,

    /* META */
    i.status,
    i.created_at,
    i.updated_at,
    i.created_by,
    i.updated_by,
    i.workspace_id,
    i.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    /* CUSTOM FIELDS (item level, repeated on each variant row) */
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM accounting_schema.inventory_items i

LEFT JOIN accounting_schema.inventory_item_detail_and_variants v
    ON v.inventory_id = i.id
    AND v.status = 'active'

LEFT JOIN user_schema.locations loc ON i.location_id = loc.id::text
LEFT JOIN user_schema.users created_user ON i.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON i.updated_by = updated_user.id

LEFT JOIN public.mv_inventory_item_bundle_products_agg b
    ON b.inventory_item_id = i.id

LEFT JOIN (
    SELECT t.inventory_item_detail_and_variant_id, array_agg(DISTINCT t.tag ORDER BY t.tag) AS tags
    FROM accounting_schema.inventory_item_tags t
    WHERE t.status = 'active' AND t.tag IS NOT NULL
    GROUP BY t.inventory_item_detail_and_variant_id
) tags_agg ON tags_agg.inventory_item_detail_and_variant_id = v.id

LEFT JOIN (
    SELECT bc.inventory_item_detail_and_variant_id, array_agg(DISTINCT bc.barcode ORDER BY bc.barcode) AS barcodes
    FROM accounting_schema.inventory_item_barcodes bc
    WHERE bc.status = 'active' AND bc.barcode IS NOT NULL
    GROUP BY bc.inventory_item_detail_and_variant_id
) barcodes_agg ON barcodes_agg.inventory_item_detail_and_variant_id = v.id

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cf.*)) AS custom_fields
    FROM public.mv_inventory_item_custom_fields cf
    WHERE cf.inventory_item_id = i.id
) cf_agg ON true

WHERE i.status NOT IN ('DELETED', 'DRAFT', 'deleted', 'draft');

CREATE UNIQUE INDEX idx_mv_inventory_items_pk
ON public.mv_inventory_items(row_id);

CREATE INDEX idx_mv_inventory_items_item_id
ON public.mv_inventory_items(id);

CREATE INDEX idx_mv_inventory_items_tenant_workspace
ON public.mv_inventory_items(tenant_id, workspace_id);

CREATE INDEX idx_mv_inventory_items_item_name
ON public.mv_inventory_items(item_name);

CREATE INDEX idx_mv_inventory_items_sku
ON public.mv_inventory_items(sku);

CREATE INDEX idx_mv_inventory_items_item_type
ON public.mv_inventory_items(item_type);

CREATE INDEX idx_mv_inventory_items_item_category
ON public.mv_inventory_items(item_category);

CREATE INDEX idx_mv_inventory_items_is_variant
ON public.mv_inventory_items(is_variant);

CREATE INDEX idx_mv_inventory_items_location
ON public.mv_inventory_items(location_id);

CREATE INDEX idx_mv_inventory_items_created_at
ON public.mv_inventory_items(created_at);

CREATE INDEX idx_mv_inventory_items_tags_gin
ON public.mv_inventory_items USING gin (tags);
