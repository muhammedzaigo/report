-- One row per bundle item: its component products aggregated
CREATE MATERIALIZED VIEW public.mv_inventory_item_bundle_products_agg AS
SELECT
    bp.inventory_item_id,

    COUNT(*) AS bundle_product_count,
    COALESCE(SUM(bp.qty * bp.unit_cost), 0) AS bundle_total_cost,
    COALESCE(SUM(bp.qty * bp.selling_price), 0) AS bundle_total_selling_price,

    jsonb_agg(
        jsonb_build_object(
            'id', bp.id,
            'item_id', bp.item_id,
            'item_name', comp.item_name,
            'item_type', comp.item_type,
            'inventory_item_detail_and_variant_id', bp.inventory_item_detail_and_variant_id,
            'sku', var.sku,
            'qty', bp.qty,
            'unit_cost', bp.unit_cost,
            'selling_price', bp.selling_price,
            'uom_id', bp.uom_id,
            'is_base_uom', bp.is_base_uom,
            'warehouse_id', bp.warehouse_id,
            'truck_id', bp.truck_id
        )
        ORDER BY comp.item_name, var.sku
    ) AS bundle_products

FROM accounting_schema.inventory_item_bundle_products bp
LEFT JOIN accounting_schema.inventory_items comp
    ON comp.id = bp.item_id
LEFT JOIN accounting_schema.inventory_item_detail_and_variants var
    ON var.id = bp.inventory_item_detail_and_variant_id
WHERE bp.status = 'active'
GROUP BY bp.inventory_item_id;

CREATE UNIQUE INDEX idx_mv_inventory_item_bundle_products_agg_pk
ON public.mv_inventory_item_bundle_products_agg(inventory_item_id);
