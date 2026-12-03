// Verifies the RLM_ConfiguratorApi Named Credential can authenticate (client-credentials flow) and reach the org's REST API.
// Run: sf apex run -o <org> -f scripts/check_named_credential.apex   -> expect "HTTP 200"
HttpRequest req = new HttpRequest();
req.setEndpoint('callout:RLM_ConfiguratorApi/services/data/v67.0/limits');
req.setMethod('GET');
HttpResponse res = new Http().send(req);
System.debug(LoggingLevel.ERROR, 'NC_CHECK HTTP ' + res.getStatusCode() + ' ' + res.getBody().left(200));
