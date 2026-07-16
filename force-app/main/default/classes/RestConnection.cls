/**
 * Handles metadata (sync) and data (query/search) requests for the REST-backed
 * Salesforce Connect custom adapter.
 *
 * NOTE: skeleton only. The sync/query/search bodies are implemented in the
 * "Implement RestConnection" step; kept minimal here so RestConnectionProvider
 * compiles and the package stays deployable.
 */
global class RestConnection extends DataSource.Connection {

    private final DataSource.ConnectionParams connectionParams;

    global RestConnection(DataSource.ConnectionParams connectionParams) {
        this.connectionParams = connectionParams;
    }

    /**
     * Describes the external tables/columns that become External Objects.
     * TODO: implemented in the RestConnection step.
     */
    global override List<DataSource.Table> sync() {
        return new List<DataSource.Table>();
    }

    /**
     * Handles SOQL against the external objects via a live REST callout.
     * TODO: implemented in the RestConnection step.
     */
    global override DataSource.TableResult query(DataSource.QueryContext context) {
        return DataSource.TableResult.get(context, new List<Map<String, Object>>());
    }

    /**
     * Handles SOSL across external objects.
     * TODO: implemented in the RestConnection step.
     */
    global override List<DataSource.TableResult> search(DataSource.SearchContext context) {
        return new List<DataSource.TableResult>();
    }
}
