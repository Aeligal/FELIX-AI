// Recursive-descent JSON parser: one function per kind of value.
#include "json.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>

namespace json {

const Value* Value::get(const std::string& key) const {
  if (type != Type::Object) return nullptr;
  for (const auto& f : fields)
    if (f.first == key) return &f.second;
  return nullptr;
}

namespace {

class Parser {
 public:
  explicit Parser(const std::string& t) : s(t) {}

  bool document(Value& out, std::string& error) {
    skipSpace();
    if (!value(out, 0)) {
      error = err + " at character " + std::to_string(pos);
      return false;
    }
    skipSpace();
    if (pos != s.size()) {
      error = "unexpected text after the JSON value at character " + std::to_string(pos);
      return false;
    }
    return true;
  }

 private:
  const std::string& s;
  size_t pos = 0;
  std::string err;

  bool fail(const char* msg) {
    if (err.empty()) err = msg;
    return false;
  }
  void skipSpace() {
    while (pos < s.size() && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r' || s[pos] == '\n'))
      ++pos;
  }
  bool literal(const char* word) {
    size_t n = 0;
    while (word[n]) ++n;
    if (s.compare(pos, n, word) != 0) return fail("invalid literal");
    pos += n;
    return true;
  }

  bool value(Value& v, int depth) {
    if (depth > 32) return fail("nesting too deep");
    if (pos >= s.size()) return fail("unexpected end of input");
    char c = s[pos];
    if (c == '{') return object(v, depth);
    if (c == '[') return array(v, depth);
    if (c == '"') {
      v.type = Value::Type::String;
      return string(v.text);
    }
    if (c == 't') { v.type = Value::Type::Bool; v.boolean = true; return literal("true"); }
    if (c == 'f') { v.type = Value::Type::Bool; v.boolean = false; return literal("false"); }
    if (c == 'n') { v.type = Value::Type::Null; return literal("null"); }
    if (c == '-' || (c >= '0' && c <= '9')) return numberValue(v);
    return fail("unexpected character");
  }

  bool numberValue(Value& v) {
    // Check the JSON number grammar, then let strtod do the conversion.
    size_t start = pos;
    if (s[pos] == '-') ++pos;
    size_t digits = pos;
    while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos;
    if (pos == digits) return fail("bad number");
    if (pos < s.size() && s[pos] == '.') {
      ++pos;
      size_t frac = pos;
      while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos;
      if (pos == frac) return fail("bad number");
    }
    if (pos < s.size() && (s[pos] == 'e' || s[pos] == 'E')) {
      ++pos;
      if (pos < s.size() && (s[pos] == '+' || s[pos] == '-')) ++pos;
      size_t exp = pos;
      while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos;
      if (pos == exp) return fail("bad number");
    }
    std::string token = s.substr(start, pos - start);
    v.type = Value::Type::Number;
    v.number = std::strtod(token.c_str(), nullptr);
    return true;
  }

  static void appendUtf8(std::string& out, unsigned cp) {
    if (cp < 0x80) {
      out += static_cast<char>(cp);
    } else if (cp < 0x800) {
      out += static_cast<char>(0xC0 | (cp >> 6));
      out += static_cast<char>(0x80 | (cp & 0x3F));
    } else if (cp < 0x10000) {
      out += static_cast<char>(0xE0 | (cp >> 12));
      out += static_cast<char>(0x80 | ((cp >> 6) & 0x3F));
      out += static_cast<char>(0x80 | (cp & 0x3F));
    } else {
      out += static_cast<char>(0xF0 | (cp >> 18));
      out += static_cast<char>(0x80 | ((cp >> 12) & 0x3F));
      out += static_cast<char>(0x80 | ((cp >> 6) & 0x3F));
      out += static_cast<char>(0x80 | (cp & 0x3F));
    }
  }

  bool hex4(unsigned& cp) {
    if (pos + 4 > s.size()) return fail("bad \\u escape");
    cp = 0;
    for (int i = 0; i < 4; ++i) {
      char c = s[pos++];
      cp <<= 4;
      if (c >= '0' && c <= '9') cp |= static_cast<unsigned>(c - '0');
      else if (c >= 'a' && c <= 'f') cp |= static_cast<unsigned>(c - 'a' + 10);
      else if (c >= 'A' && c <= 'F') cp |= static_cast<unsigned>(c - 'A' + 10);
      else return fail("bad \\u escape");
    }
    return true;
  }

  bool string(std::string& out) {
    ++pos;  // opening quote
    out.clear();
    while (pos < s.size()) {
      char c = s[pos++];
      if (c == '"') return true;
      if (static_cast<unsigned char>(c) < 0x20) return fail("control character in string");
      if (c != '\\') {
        out += c;
        continue;
      }
      if (pos >= s.size()) break;
      char e = s[pos++];
      switch (e) {
        case '"': out += '"'; break;
        case '\\': out += '\\'; break;
        case '/': out += '/'; break;
        case 'b': out += '\b'; break;
        case 'f': out += '\f'; break;
        case 'n': out += '\n'; break;
        case 'r': out += '\r'; break;
        case 't': out += '\t'; break;
        case 'u': {
          unsigned cp = 0;
          if (!hex4(cp)) return false;
          // Surrogate pair (characters outside the basic plane).
          if (cp >= 0xD800 && cp <= 0xDBFF && s.compare(pos, 2, "\\u") == 0) {
            pos += 2;
            unsigned lo = 0;
            if (!hex4(lo)) return false;
            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
          }
          appendUtf8(out, cp);
          break;
        }
        default: return fail("bad escape in string");
      }
    }
    return fail("unterminated string");
  }

  bool array(Value& v, int depth) {
    ++pos;  // [
    v.type = Value::Type::Array;
    skipSpace();
    if (pos < s.size() && s[pos] == ']') { ++pos; return true; }
    for (;;) {
      skipSpace();
      v.items.emplace_back();
      if (!value(v.items.back(), depth + 1)) return false;
      skipSpace();
      if (pos >= s.size()) return fail("unterminated array");
      if (s[pos] == ',') { ++pos; continue; }
      if (s[pos] == ']') { ++pos; return true; }
      return fail("expected ',' or ']'");
    }
  }

  bool object(Value& v, int depth) {
    ++pos;  // {
    v.type = Value::Type::Object;
    skipSpace();
    if (pos < s.size() && s[pos] == '}') { ++pos; return true; }
    for (;;) {
      skipSpace();
      if (pos >= s.size() || s[pos] != '"') return fail("expected a field name");
      std::string key;
      if (!string(key)) return false;
      skipSpace();
      if (pos >= s.size() || s[pos] != ':') return fail("expected ':'");
      ++pos;
      skipSpace();
      v.fields.emplace_back(key, Value());
      if (!value(v.fields.back().second, depth + 1)) return false;
      skipSpace();
      if (pos >= s.size()) return fail("unterminated object");
      if (s[pos] == ',') { ++pos; continue; }
      if (s[pos] == '}') { ++pos; return true; }
      return fail("expected ',' or '}'");
    }
  }
};

}  // namespace

bool parse(const std::string& text, Value& out, std::string& error) {
  out = Value();
  Parser p(text);
  return p.document(out, error);
}

std::string quote(const std::string& s) {
  std::string out = "\"";
  for (char c : s) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (static_cast<unsigned char>(c) < 0x20) {
          char buf[16];
          std::snprintf(buf, sizeof buf, "\\u%04x", static_cast<unsigned>(c));
          out += buf;
        } else {
          out += c;
        }
    }
  }
  return out + "\"";
}

std::string number(double v) {
  if (!std::isfinite(v)) return "0";
  char buf[32];
  std::snprintf(buf, sizeof buf, "%.9g", v);
  return buf;
}

std::string floatArray(const std::vector<float>& v) {
  std::string out = "[";
  for (size_t i = 0; i < v.size(); ++i) {
    if (i) out += ",";
    out += number(v[i]);
  }
  return out + "]";
}

}  // namespace json
