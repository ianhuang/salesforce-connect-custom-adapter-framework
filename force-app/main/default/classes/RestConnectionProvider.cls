/**
 * Salesforce Connect custom adapter entry point (Apex Connector Framework).
 *
 * Referenced by an External Data Source of type "Salesforce Connect: Custom".
 * Declares the adapter's read-only capabilities and how it authenticates, then
 * hands back a RestConnection that does the actual sync/query/search work.
 */
global class RestConnectionProvider extends DataSource.Provider {

    /**
     * Read-only adapter: expose SOQL (ROW_QUERY) and SOSL (SEARCH) only.
     * Server-driven pagination lets the external REST API control paging via a
     * continuation token instead of Salesforce re-fetching the full result set.
     */
    global override List<DataSource.Capability> getCapabilities() {
        return new List<DataSource.Capability>{
            DataSource.Capability.ROW_QUERY,
            DataSource.Capability.SEARCH,
            DataSource.Capability.QUERY_PAGINATION_SERVER_DRIVEN
        };
    }

    /**
     * Authentication is delegated to the platform Named Credential (named
     * principal / shared service account), so the adapter itself performs no
     * per-user auth and advertises ANONYMOUS.
     */
    global override List<DataSource.AuthenticationCapability> getAuthenticationCapabilities() {
        return new List<DataSource.AuthenticationCapability>{
            DataSource.AuthenticationCapability.ANONYMOUS
        };
    }

    global override DataSource.Connection getConnection(DataSource.ConnectionParams connectionParams) {
        return new RestConnection(connectionParams);
    }
}
