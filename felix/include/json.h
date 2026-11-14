// A very small JSON reader/writer, just enough for our line protocol.
// Supports null, true/false, numbers, strings, arrays and objects.
#pragma once
#include <string>
#include <utility>
#include <vector>

namespace json {

struct Value {
  enum class Type { Null, Bool, Number, String, Array, Object };
  Type type = Type::Null;
  bool boolean = false;
  double number = 0.0;
  std::string text;                                   // for String
  std::vector<Value> items;                           // for Array
  std::vector<std::pair<std::string, Value>> fields;  // for Object (in order)

  bool isNull() const { return type == Type::Null; }
  bool isBool() const { return type == Type::Bool; }
  bool isNumber() const { return type == Type::Number; }
  bool isString() const { return type == Type::String; }
  bool isArray() const { return type == Type::Array; }
  bool isObject() const { return type == Type::Object; }

  // Field lookup for objects. Returns nullptr if missing (or not an object).
  const Value* get(const std::string& key) const;
};

// Parses a complete JSON document. On failure returns false and sets `error`.
bool parse(const std::string& text, Value& out, std::string& error);

// Writes a string as a JSON string literal, with quotes and escapes.
std::string quote(const std::string& s);

// Writes a number. Floats use 9 significant digits, enough to read back the
// exact same float. NaN/inf are not valid JSON and are written as 0.
std::string number(double v);

// Writes [a,b,c] from floats.
std::string floatArray(const std::vector<float>& v);

}  // namespace json
