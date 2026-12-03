/**
 * Read-only data access for the bundle configurator action.
 *
 * All queries enforce the running user's CRUD/FLS. Methods are virtual so unit
 * tests can substitute in-memory data (see RLM_AI_BundleConfiguratorServiceTest).
 */
public inherited sharing virtual class RLM_AI_BundleConfiguratorSelector {

    /**
     * @param quoteId Quote Id
     * @return The quote with Pricebook2Id (and CurrencyIsoCode in multi-currency orgs), or null
     */
    public virtual Quote getQuote(Id quoteId) {
        String soql = 'SELECT Id, Pricebook2Id' + (UserInfo.isMultiCurrencyOrganization() ? ', CurrencyIsoCode' : '')
            + ' FROM Quote WHERE Id = :quoteId LIMIT 1';
        List<Quote> quotes = (List<Quote>) Database.queryWithBinds(
            soql, new Map<String, Object>{ 'quoteId' => quoteId }, AccessLevel.USER_MODE);
        return quotes.isEmpty() ? null : quotes[0];
    }

    /**
     * @param parentProductId Product of the bundle line
     * @param childProductIds Candidate component products
     * @return Component definitions linking the bundle product to each child product
     */
    public virtual List<ProductRelatedComponent> getComponents(Id parentProductId, Set<Id> childProductIds) {
        return [
            SELECT Id, ChildProductId, ChildProduct.Name, ProductRelationshipTypeId,
                   Quantity, DoesBundlePriceIncludeChild, QuantityScaleMethod
            FROM ProductRelatedComponent
            WHERE ParentProductId = :parentProductId AND ChildProductId IN :childProductIds
            WITH USER_MODE
        ];
    }

    /**
     * @param parentProductId Product of the bundle line
     * @return Every component definition of the bundle product, by child product name
     */
    public virtual List<ProductRelatedComponent> getBundleComponents(Id parentProductId) {
        return [
            SELECT Id, ChildProductId, ChildProduct.Name
            FROM ProductRelatedComponent
            WHERE ParentProductId = :parentProductId
            WITH USER_MODE
            ORDER BY ChildProduct.Name
            LIMIT 500
        ];
    }

    /**
     * @param productIds Products to resolve
     * @return Selling model options for each product
     */
    public virtual List<ProductSellingModelOption> getSellingModelOptions(Set<Id> productIds) {
        return [
            SELECT Id, Product2Id, ProductSellingModelId, IsDefault
            FROM ProductSellingModelOption
            WHERE Product2Id IN :productIds
            WITH USER_MODE
        ];
    }

    /**
     * @param pricebookId Quote price book
     * @param currencyCode Quote currency; ignored when the org is not multi-currency
     * @param productIds Products to price
     * @return Active price book entries, one per product, selling model and currency
     */
    public virtual List<PricebookEntry> getPricebookEntries(Id pricebookId, String currencyCode, Set<Id> productIds) {
        Boolean filterCurrency = UserInfo.isMultiCurrencyOrganization() && String.isNotBlank(currencyCode);
        String soql = 'SELECT Id, UnitPrice, Product2Id, ProductSellingModelId FROM PricebookEntry'
            + ' WHERE Pricebook2Id = :pricebookId AND Product2Id IN :productIds AND IsActive = true'
            + (filterCurrency ? ' AND CurrencyIsoCode = :currencyCode' : '');
        return (List<PricebookEntry>) Database.queryWithBinds(
            soql,
            new Map<String, Object>{
                'pricebookId' => pricebookId,
                'productIds' => productIds,
                'currencyCode' => currencyCode
            },
            AccessLevel.USER_MODE
        );
    }
}
