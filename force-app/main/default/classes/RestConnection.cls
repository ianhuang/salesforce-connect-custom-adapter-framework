/**
 * Handles metadata (sync) and data (query/search) requests for the OData-backed
 * Salesforce Connect custom adapter.
 *
 * External system: the public Northwind OData v2 service
 * (https://services.odata.org/Northwind/Northwind.svc/). This adapter exposes
 * the Products entity set as a read-only external object.
 *
 * OData specifics handled here:
 * - JSON is requested with $format=json. The live service returns OData v3 JSON:
 *   collections as {"value":[...]} and a single entity as a flat object. The
 *   parser also falls back to the v2 "d" envelope ({"d":{"results":[...]}} /
 *   {"d":{...}}) for robustness across service versions.
 * - A single entity is addressed by key with parentheses, e.g. /Products(1).
 * - Edm.Decimal values (UnitPrice) are serialized as strings and are coerced
 *   back to Decimal.
 *
 * Design notes:
 * - The schema returned by sync() and the JSON->row mapping in mapRecord() are
 *   centralized in the follow-up RestSchema/RestRecordMapper step; the callout
 *   plumbing (paging, error handling) in the RestCalloutService step. They are
 *   inlined here so the adapter is functional and self-contained now.
 * - DataSource.QueryUtils filters/sorts/pages locally. Per Salesforce docs it is
 *   a development convenience and is NOT supported for production callouts: the
 *   external system should perform this work (OData supports $filter, $orderby,
 *   $top, $skip). See the TODO(pushDownFilters) marker.
 */
global class RestConnection extends DataSource.Connection {

    /** Named Credential that supplies the base URL (Northwind, anonymous auth). */
    private static final String NAMED_CREDENTIAL = 'Northwind';

    /** External object / table developer name produced by sync(). */
    private static final String TABLE_NAME = 'NorthwindProduct';

    /** OData entity set path (relative to the Named Credential base URL). */
    private static final String RESOURCE_PATH = '/Products';

    /** Base URL used to build the DisplayUrl link back to the source entity. */
    private static final String RECORD_LINK_BASE =
        'https://services.odata.org/Northwind/Northwind.svc/Products';

    private final DataSource.ConnectionParams connectionParams;

    global RestConnection(DataSource.ConnectionParams connectionParams) {
        this.connectionParams = connectionParams;
    }

    /**
     * Describes the external tables/columns that become External Objects when an
     * admin clicks "Validate and Sync" on the External Data Source.
     * ExternalId and DisplayUrl are required indirect-lookup columns.
     */
    global override List<DataSource.Table> sync() {
        List<DataSource.Column> columns = new List<DataSource.Column>();
        columns.add(DataSource.Column.text('ExternalId', 255));
        columns.add(DataSource.Column.url('DisplayUrl'));
        columns.add(DataSource.Column.text('Name', 255));
        columns.add(DataSource.Column.text('QuantityPerUnit', 255));
        columns.add(DataSource.Column.number('UnitPrice', 16, 2));
        columns.add(DataSource.Column.integer('UnitsInStock', 18));
        columns.add(DataSource.Column.integer('UnitsOnOrder', 18));
        columns.add(DataSource.Column.integer('ReorderLevel', 18));
        columns.add(DataSource.Column.boolean('Discontinued'));
        columns.add(DataSource.Column.integer('CategoryID', 18));
        columns.add(DataSource.Column.integer('SupplierID', 18));

        List<DataSource.Table> tables = new List<DataSource.Table>();
        tables.add(DataSource.Table.get(TABLE_NAME, 'Name', columns));
        return tables;
    }

    /**
     * Handles SOQL against the external object via a live OData callout.
     * Supports COUNT() aggregation and an ExternalId equality fast path that
     * fetches a single entity by key.
     */
    global override DataSource.TableResult query(DataSource.QueryContext context) {
        if (isCountQuery(context)) {
            List<Map<String, Object>> filtered =
                DataSource.QueryUtils.filter(context, fetchRows(RESOURCE_PATH));
            Map<String, Object> countRow = new Map<String, Object>();
            countRow.put(
                context.tableSelection.columnsSelected.get(0).columnName,
                filtered.size());
            return DataSource.TableResult.get(context,
                new List<Map<String, Object>>{ countRow });
        }

        List<Map<String, Object>> rows = fetchRows(buildQueryPath(context));

        // TODO(pushDownFilters): translate the remaining WHERE/ORDER BY/LIMIT to
        // OData $filter/$orderby/$top/$skip and drop QueryUtils, which is
        // dev-only per Salesforce docs.
        rows = DataSource.QueryUtils.process(context, rows);
        return DataSource.TableResult.get(context, rows);
    }

    /**
     * Handles SOSL across the external object(s). Fetches the collection per
     * selected table and lets the platform apply the search filtering.
     */
    global override List<DataSource.TableResult> search(DataSource.SearchContext context) {
        List<DataSource.TableResult> results = new List<DataSource.TableResult>();
        for (DataSource.TableSelection selection : context.tableSelections) {
            results.add(DataSource.TableResult.get(selection, fetchRows(RESOURCE_PATH)));
        }
        return results;
    }

    private Boolean isCountQuery(DataSource.QueryContext context) {
        return context.tableSelection.columnsSelected != null
            && context.tableSelection.columnsSelected.size() == 1
            && context.tableSelection.columnsSelected.get(0).aggregation
                == DataSource.QueryAggregation.COUNT;
    }

    /**
     * Builds the OData path for a query. An ExternalId equality filter is pushed
     * down to a single-entity fetch (/Products(<key>)); other predicates are
     * (for now) applied locally by QueryUtils in query().
     *
     * Note: the Products key is numeric, so the key is emitted without quotes.
     * String keys (e.g. Customers('ALFKI')) would need to be quoted.
     */
    private String buildQueryPath(DataSource.QueryContext context) {
        DataSource.Filter filter = context.tableSelection.filter;
        if (filter != null
                && filter.type == DataSource.FilterType.EQUALS
                && 'ExternalId'.equals(filter.columnName)
                && filter.columnValue != null) {
            return RESOURCE_PATH + '(' + String.valueOf(filter.columnValue) + ')';
        }
        return RESOURCE_PATH;
    }

    private List<Map<String, Object>> fetchRows(String path) {
        HttpResponse response = doCallout(withJsonFormat(path));
        return parseRows(response.getBody());
    }

    /** Appends the OData $format=json system query option to the path. */
    private String withJsonFormat(String path) {
        return path + (path.contains('?') ? '&' : '?') + '$format=json';
    }

    private HttpResponse doCallout(String path) {
        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:' + NAMED_CREDENTIAL + path);
        request.setMethod('GET');
        request.setHeader('Accept', 'application/json');
        request.setTimeout(120000);

        HttpResponse response = new Http().send(request);
        Integer status = response.getStatusCode();
        if (status < 200 || status >= 300) {
            throw new RestConnectionException(
                'OData callout to ' + path + ' failed (' + status + '): '
                    + response.getStatus());
        }
        return response;
    }

    /**
     * Parses an OData JSON body into external-object rows. Handles:
     * - v3/v4 collections: {"value":[...]}
     * - v3/v4 single entity: a flat object (possibly with odata.metadata)
     * - v2 collections: {"d":{"results":[...]}} or {"d":[...]}
     * - v2 single entity: {"d":{...}}
     */
    private List<Map<String, Object>> parseRows(String body) {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        if (String.isBlank(body)) {
            return rows;
        }

        Object parsed = JSON.deserializeUntyped(body);
        List<Object> records = new List<Object>();

        if (parsed instanceof List<Object>) {
            records = (List<Object>) parsed;
        } else if (parsed instanceof Map<String, Object>) {
            Map<String, Object> top = (Map<String, Object>) parsed;
            // Unwrap the v2 "d" envelope if present; otherwise use the top map.
            Object node = top.containsKey('d') ? top.get('d') : top;

            if (node instanceof List<Object>) {
                records = (List<Object>) node;
            } else if (node instanceof Map<String, Object>) {
                Map<String, Object> nodeMap = (Map<String, Object>) node;
                if (nodeMap.get('results') instanceof List<Object>) {
                    records = (List<Object>) nodeMap.get('results');
                } else if (nodeMap.get('value') instanceof List<Object>) {
                    records = (List<Object>) nodeMap.get('value');
                } else {
                    records.add(nodeMap);
                }
            }
        }

        for (Object record : records) {
            rows.add(mapRecord((Map<String, Object>) record));
        }
        return rows;
    }

    /**
     * Maps one Northwind Product JSON record onto the external object's columns.
     */
    private Map<String, Object> mapRecord(Map<String, Object> source) {
        String externalId = toStr(source.get('ProductID'));
        Map<String, Object> row = new Map<String, Object>();
        row.put('ExternalId', externalId);
        row.put('DisplayUrl', externalId == null ? null : RECORD_LINK_BASE + '(' + externalId + ')');
        row.put('Name', source.get('ProductName'));
        row.put('QuantityPerUnit', source.get('QuantityPerUnit'));
        row.put('UnitPrice', toDecimal(source.get('UnitPrice')));
        row.put('UnitsInStock', source.get('UnitsInStock'));
        row.put('UnitsOnOrder', source.get('UnitsOnOrder'));
        row.put('ReorderLevel', source.get('ReorderLevel'));
        row.put('Discontinued', source.get('Discontinued'));
        row.put('CategoryID', source.get('CategoryID'));
        row.put('SupplierID', source.get('SupplierID'));
        return row;
    }

    private String toStr(Object value) {
        return value == null ? null : String.valueOf(value);
    }

    /** OData v2 serializes Edm.Decimal as a string, so coerce defensively. */
    private Decimal toDecimal(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Decimal) {
            return (Decimal) value;
        }
        if (value instanceof Integer) {
            return Decimal.valueOf((Integer) value);
        }
        if (value instanceof Long) {
            return Decimal.valueOf((Long) value);
        }
        if (value instanceof Double) {
            return Decimal.valueOf((Double) value);
        }
        String text = String.valueOf(value);
        return String.isBlank(text) ? null : Decimal.valueOf(text);
    }

    public class RestConnectionException extends Exception {}
}
