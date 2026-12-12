let
  mkModel = id: name: {
    inherit id name;
    cost = {
      cacheRead = 0;
      cacheWrite = 0;
      input = 0;
      output = 0;
    };
    input = [
      "text"
      "image"
    ];
    maxTokens = 128000;
  };

  thinkingLevels = {
    off = null;
    xhigh = "xhigh";
    max = "max";
  };

  mkGpt =
    id: name: off:
    mkModel id name
    // {
      contextWindow = 1050000;
      reasoning = true;
      thinkingLevelMap = thinkingLevels // {
        inherit off;
        minimal = null;
      };
    };

  mkClaude =
    id: name:
    mkModel id name
    // {
      contextWindow = 1000000;
      reasoning = true;
      thinkingLevelMap = thinkingLevels;
    };
in
{
  openai = [
    (mkGpt "gpt-6.3-astra" "GPT-6.3 Astra" null)
    (mkGpt "gpt-6.2-sol" "GPT-6.2 Sol" null)
    (mkGpt "gpt-6-luna" "GPT-6 Luna" "none")
    (mkGpt "gpt-6.1-terra" "GPT-6.1 Terra" "none")
  ];

  bedrock = [
    (
      mkModel "global.xai.grok-4.7" "Grok 4.7"
      // {
        contextWindow = 524288;
        maxTokens = 524288;
        # Pi's Bedrock transport currently sends reasoning fields only for Claude.
        reasoning = false;
      }
    )
    (mkClaude "global.anthropic.claude-fable-5-2" "Claude Fable 5.2")
    (mkClaude "global.anthropic.claude-opus-5-5" "Claude Opus 5.5")
    (mkClaude "global.anthropic.claude-sonnet-5-5" "Claude Sonnet 5.5")
  ];
}
