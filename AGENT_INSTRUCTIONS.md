# Agent Instructions: OpenAPI to Hurl Converter (Zig)

## Overview

Create a Zig program that converts an OpenAPI 3.0.4 specification into Hurl request files organized by tags.

## Program Interface

```
hurl-openapi <openapi-url> <output-folder>
```

- `<openapi-url>`: URL to download the OpenAPI JSON schema
- `<output-folder>`: Directory where Hurl files will be generated

## Requirements

### Zig Configuration
- **Zig version**: 0.15.2
- **Dependencies**: `std` library only (no external packages)
- **Error handling**: Strict - fail fast on any error

---

## Output Structure

### Folder Organization
- Create a subfolder for each unique tag in the OpenAPI spec
- Tag names are converted to kebab-case: `"My Path Foo"` → `my-path-foo`
- Endpoints with no tags go in the root output folder
- Endpoints with multiple tags go in the **first tag's** folder only
- **Overwrite** existing files if they exist

### File Naming Convention
Derive file names from HTTP method + path:

| HTTP Method | Verb Prefix |
|-------------|-------------|
| POST        | `create-`   |
| GET         | `fetch-`    |
| DELETE      | `delete-`   |
| PUT         | `update-`   |
| PATCH       | `patch-`    |

**Path to filename transformation:**
1. Take the last meaningful path segment(s)
2. Remove path parameters (e.g., `{id}`)
3. Convert to kebab-case
4. Add `.hurl` extension

**Examples:**
| Method | Path | Filename |
|--------|------|----------|
| POST | `/my-path-foos/{someId}/figures` | `create-figures.hurl` |
| GET | `/my-path-foos/choices` | `fetch-choices.hurl` |
| DELETE | `/my-path-foos/{someId}/figures/{figureId}` | `delete-figure.hurl` |

---

## Hurl File Format

### Template Structure

```hurl
# {HTTP_METHOD} {PATH}
# {OPERATION_SUMMARY_OR_DESCRIPTION}

{HTTP_METHOD} https://{{base_url}}{PATH}
Authorization: Bearer {{access_token}}
{ADDITIONAL_HEADERS}

{REQUEST_BODY_IF_APPLICABLE}
```

### URL Format
- Base URL: `https://{{base_url}}/`
- Path parameters: Keep as **literal placeholders** (e.g., `{someId}`)
- Full URL example: `https://{{base_url}}/my-path-foos/{someId}/figures`

### Headers
Always include:
```
Authorization: Bearer {{access_token}}
```

For requests with body, add:
```
Content-Type: application/json
```

### Query Parameters
- Include query parameters defined in the OpenAPI spec
- Format: `?param1=value1&param2=value2`
- Use example values from the spec if available
- Otherwise use placeholder format: `{paramName}`

### Request Body
- Include example request bodies from the OpenAPI spec
- Look for examples in this order:
  1. `requestBody.content.application/json.example`
  2. `requestBody.content.application/json.examples.*` (first one)
  3. Generate from `requestBody.content.application/json.schema` if no examples exist
- Format as pretty-printed JSON

### Authentication/Security Schemes
- Parse security schemes from the OpenAPI spec
- For Bearer auth: `Authorization: Bearer {{access_token}}`
- For API key: Include the appropriate header or query param
- Apply global security requirements unless overridden at operation level

---

## OpenAPI Parsing Details

### Supported Version
- OpenAPI 3.0.4 only

### Key Paths to Parse
```
openapi                           # Version check
info                              # API metadata
servers                           # Base URL (optional reference)
paths                             # All endpoints
  /{path}
    {method}
      tags                        # For folder organization
      summary                     # For comments
      description                 # For comments
      parameters                  # Query params, path params
      requestBody                 # Request body schema/examples
      security                    # Operation-level security
components
  schemas                         # For generating example bodies
  securitySchemes                 # Authentication methods
security                          # Global security requirements
```

### Resolving $ref
- Handle `$ref` references to `#/components/schemas/...`
- Recursively resolve nested references
- Handle circular references gracefully (use empty object or stop at depth)

---

## Implementation Steps

### 1. HTTP Download
- Use `std.http.Client` to fetch the OpenAPI JSON from the URL
- Parse response as JSON using `std.json`

### 2. Parse OpenAPI Structure
- Validate it's OpenAPI 3.0.x
- Extract all paths and their operations
- Build a map of tag → operations

### 3. Generate Example Bodies
When no example exists, generate from schema:
- `string` → `"string"`
- `integer` → `0`
- `number` → `0.0`
- `boolean` → `false`
- `array` → `[]` or `[{generated_item}]`
- `object` → Generate each property recursively
- Use `enum` first value if present
- Use `default` value if present
- Use `example` value if present

### 4. Create Folder Structure
```
output-folder/
├── my-path-foo/
│   ├── create-figures.hurl
│   ├── fetch-choices.hurl
│   └── delete-figure.hurl
├── another-tag/
│   └── ...
└── untagged-endpoint.hurl  # No tags = root folder
```

### 5. Write Hurl Files
- Create directories as needed
- Write each .hurl file with proper formatting
- Overwrite existing files

---

## Example Output

For `POST /my-path-foos/{someId}/figures`:

**File:** `my-path-foo/create-figures.hurl`

```hurl
# POST /my-path-foos/{someId}/figures
# Upload a figure for a My Path Foo

POST https://{{base_url}}/my-path-foos/{someId}/figures
Authorization: Bearer {{access_token}}
Content-Type: application/json

{
  "name": "string",
  "data": "string",
  "mimeType": "image/png"
}
```

For `GET /my-path-foos/choices?type=all`:

**File:** `my-path-foo/fetch-choices.hurl`

```hurl
# GET /my-path-foos/choices
# Fetch available choices for My Path Foos

GET https://{{base_url}}/my-path-foos/choices?type=all
Authorization: Bearer {{access_token}}
```

---

## Error Handling

Fail immediately with descriptive error messages for:
- Network errors downloading the spec
- Invalid JSON
- Not a valid OpenAPI 3.0.x document
- Missing required fields (paths, etc.)
- File system errors (can't create directory, can't write file)
- Unresolvable `$ref` references

---

## Testing the Implementation

Test with the actual OpenAPI spec to verify:
1. All tags create correct folders
2. All endpoints create correctly named files
3. Request bodies match examples from spec
4. Query parameters are included
5. Path parameters remain as `{paramName}`
6. Headers are correct

---

## Project Structure Suggestion

```
src/
├── main.zig           # Entry point, CLI parsing
├── http.zig           # HTTP client wrapper
├── openapi.zig        # OpenAPI JSON parsing
├── hurl.zig           # Hurl file generation
└── utils.zig          # String utilities (kebab-case, etc.)
build.zig              # Zig build configuration
```
