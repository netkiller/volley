#!/usr/bin/env python3
"""
Builds volley/Resources/volley_en_words.txt — a clean, frequency-ranked English word list
combining Google Trillion Word Corpus top-20k (validated against macOS dictionary + inflections)
and curated modern software/AI/business vocabulary.
"""

import os
import re
import sys

ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GOOGLE_20K = "/tmp/google_20k.txt"
SYS_DICT = "/usr/share/dict/words"
OUT_PATH = os.path.join(ROOT_DIR, "volley", "Resources", "volley_en_words.txt")

BLOCKLIST = {
    "www", "http", "https", "html", "htm", "php", "asp", "aspx", "jsp", "cgi",
    "jpg", "jpeg", "gif", "png", "bmp", "swf", "pdf", "doc", "xls", "ppt",
    "com", "org", "net", "edu", "gov", "mil", "int", "biz", "info", "html",
    "nbsp", "href", "src", "img", "div", "span", "tbody", "thead", "tr", "td",
    "aaa", "bbb", "ccc", "ddd", "eee", "fff", "xxx", "yyy", "zzz", "lol", "omg",
    "wtf", "porn", "porno", "hentai", "milf", "boobs", "tits", "cock", "dick",
    "pussy", "fuck", "fucking", "shit", "bitch", "asshole", "whore", "slut",
    "nude", "naked", "xxx", "sex", "sexy", "erotic", "viagra", "cialis",
}

CURATED_MODERN_WORDS = [
    # Everyday & office high-value words
    "workflow", "workflows", "roadmap", "onboarding", "dashboard", "dashboards",
    "milestone", "milestones", "deliverable", "deliverables", "stakeholder", "stakeholders",
    "feedback", "brainstorm", "brainstorming", "checklist", "spreadsheet", "spreadsheets",
    "presentation", "presentations", "collaboration", "collaborate", "productivity",
    "prioritize", "optimization", "optimize", "streamline", "scalable", "scalability",
    "reliability", "maintainable", "maintainability", "availability", "observability",
    "notification", "notifications", "subscription", "subscriptions", "authentication",
    "authorization", "configuration", "configurations", "documentation", "implementation",
    "implementations", "infrastructure", "architecture", "architectures", "performance",
    "compatibility", "accessibility", "localization", "internationalization", "customization",
    # Software engineering & systems
    "typescript", "javascript", "python", "golang", "kotlin", "swift", "swiftui", "xcode",
    "macos", "iphone", "ipad", "android", "linux", "ubuntu", "debian", "homebrew",
    "github", "gitlab", "bitbucket", "docker", "kubernetes", "container", "containers",
    "microservice", "microservices", "serverless", "monorepo", "changelog", "markdown",
    "localhost", "middleware", "endpoint", "endpoints", "webhook", "webhooks", "websocket",
    "websockets", "protobuf", "graphql", "postgres", "postgresql", "sqlite", "mysql",
    "mongodb", "redis", "kafka", "elasticsearch", "clickhouse", "supabase", "cloudflare",
    "vercel", "nginx", "apache", "terraform", "ansible", "prometheus", "grafana", "istio",
    "refactor", "refactoring", "benchmark", "benchmarking", "telemetry", "debugging",
    "debugger", "compiler", "interpreter", "runtime", "framework", "frameworks", "library",
    "libraries", "package", "packages", "dependency", "dependencies", "repository",
    "repositories", "deployment", "deployments", "pipeline", "pipelines", "rollback",
    "canary", "staging", "production", "sandbox", "sandboxing", "virtualization",
    "async", "await", "asynchronous", "synchronous", "concurrency", "concurrent",
    "parallelism", "coroutine", "coroutines", "thread", "threads", "multithreading",
    "deadlock", "mutex", "semaphore", "callback", "callbacks", "closure", "closures",
    "generic", "generics", "polymorphism", "encapsulation", "abstraction", "inheritance",
    "interface", "interfaces", "protocol", "protocols", "algorithm", "algorithms",
    "hashmap", "hashtable", "linkedlist", "recursion", "recursive", "iteration", "iterative",
    "serialization", "deserialization", "encryption", "decryption", "signature", "certificate",
    "oauth", "token", "tokens", "refresh", "payload", "header", "headers", "metadata",
    "schema", "migration", "migrations", "transaction", "transactions", "replication",
    "sharding", "partitioning", "caching", "invalidation", "throughput", "latency",
    "bandwidth", "bottleneck", "profiling", "profiler", "memory", "allocation", "garbage",
    "pointer", "pointers", "buffer", "overflow", "underflow", "regex", "parser", "lexer",
    "frontend", "backend", "fullstack", "devops", "devsecops", "sysadmin", "automate",
    "automation", "scripting", "terminal", "command", "commands", "shortcut", "shortcuts",
    "plugin", "plugins", "extension", "extensions", "widget", "widgets", "component",
    "components", "template", "templates", "snippet", "snippets", "linter", "formatter",
    "webpack", "vite", "nextjs", "react", "svelte", "angular", "tailwind", "electron",
    "flutter", "fastapi", "django", "flask", "springboot", "gradle", "maven", "cargo",
    # AI & Machine Learning
    "chatgpt", "openai", "claude", "gemini", "deepseek", "anthropic", "huggingface",
    "pytorch", "tensorflow", "transformer", "transformers", "attention", "tokenizer",
    "tokenization", "embedding", "embeddings", "vector", "vectors", "inference",
    "quantization", "quantized", "finetune", "finetuning", "pretraining", "alignment",
    "hallucination", "hallucinations", "multimodal", "agentic", "reasoning", "prompting",
    "completion", "completions", "prediction", "predictions", "autocomplete", "suggestion",
    "suggestions", "context", "benchmark", "dataset", "datasets", "checkpoint", "checkpoints",
    "gradient", "backpropagation", "overfitting", "underfitting", "regularization",
    "hyperparameter", "hyperparameters", "epoch", "epochs", "batch", "batches", "neural",
    "network", "networks", "diffusion", "generative", "synthetic", "classification",
    "regression", "clustering", "reinforcement", "distillation", "pruning", "ollama",
    # Products & platforms
    "notion", "figma", "slack", "discord", "telegram", "wechat", "alipay", "stripe",
    "youtube", "twitter", "linkedin", "reddit", "stackoverflow", "wikipedia", "google",
    "apple", "microsoft", "amazon", "nvidia", "intel", "anthropic", "cloudflare",
    "shuangpin", "pinyin", "volley",
]


def load_system_dict():
    words = set()
    if os.path.exists(SYS_DICT):
        with open(SYS_DICT, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                w = line.strip().lower()
                if w.isascii() and w.isalpha():
                    words.add(w)
    return words


def is_valid_english_word(w, sys_dict):
    if w in sys_dict:
        return True
    # Allow common English inflections of valid base words
    suffix_rules = [
        ("ies", "y"),
        ("ied", "y"),
        ("ier", "y"),
        ("iest", "y"),
        ("ves", "f"),
        ("ves", "fe"),
        ("es", ""),
        ("s", ""),
        ("ing", ""),
        ("ing", "e"),
        ("ed", ""),
        ("ed", "e"),
        ("er", ""),
        ("er", "e"),
        ("est", ""),
        ("est", "e"),
        ("ly", ""),
        ("ness", ""),
        ("ment", ""),
        ("tion", "te"),
        ("ation", "e"),
    ]
    for suf, rep in suffix_rules:
        if len(w) > len(suf) + 2 and w.endswith(suf):
            stem = w[: -len(suf)] + rep
            if stem in sys_dict:
                return True
            # Handle doubled final consonant (e.g. running -> run, stopped -> stop)
            if suf in ("ing", "ed", "er", "est") and len(stem) >= 3 and stem[-1] == stem[-2]:
                if stem[:-1] in sys_dict:
                    return True
    return False


def main():
    if not os.path.exists(GOOGLE_20K):
        print(f"Error: {GOOGLE_20K} not found", file=sys.stderr)
        sys.exit(1)

    sys_dict = load_system_dict()
    curated_set = set(CURATED_MODERN_WORDS)
    selected = []
    seen = set()

    with open(GOOGLE_20K, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            w = line.strip().lower()
            if len(w) < 3 or len(w) > 24:
                continue
            if not re.fullmatch(r"[a-z]+", w):
                continue
            if w in BLOCKLIST or w in seen:
                continue
            if w in curated_set or is_valid_english_word(w, sys_dict):
                seen.add(w)
                selected.append(w)

    # Append curated modern/tech words not already in Google 20k with high-mid rank
    # Insert them after top 1500 everyday words so everyday words ("the", "that", "think") stay #1,
    # while modern tech words ("kubernetes", "typescript", "tokenizer") are always present and high-ranked!
    insert_pos = min(1500, len(selected))
    extra_curated = [w for w in CURATED_MODERN_WORDS if w not in seen and len(w) >= 3]
    final_words = selected[:insert_pos] + extra_curated + selected[insert_pos:]

    with open(OUT_PATH, "w", encoding="utf-8") as f:
        f.write("\n".join(final_words) + "\n")

    size_kb = os.path.getsize(OUT_PATH) / 1024.0
    print(f"Built {OUT_PATH} ({size_kb:.1f} KB): {len(final_words)} frequency-ranked English words")
    print("Top 15:", final_words[:15])
    for prefix in ["th", "impl", "conf", "kuber", "type", "algor", "tomor", "trans"]:
        hits = [w for w in final_words if w.startswith(prefix) and len(w) > len(prefix)][:5]
        print(f"  {prefix:6s} -> {hits}")


if __name__ == "__main__":
    main()
