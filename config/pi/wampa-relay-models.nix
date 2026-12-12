{
  modelCatalog,
  bedrockBaseUrl,
  openAIBaseUrl,
}:

{
  providers = {
    openai-proxy = {
      api = "openai-responses";
      apiKey = "dummy-key-not-required";
      baseUrl = openAIBaseUrl;
      compat.sessionAffinityFormat = "openai-nosession";
      models = modelCatalog.openai;
    };
    bedrock-proxy = {
      api = "bedrock-converse-stream";
      apiKey = "dummy-key-not-required";
      baseUrl = bedrockBaseUrl;
      models = modelCatalog.bedrock;
    };
  };
}
