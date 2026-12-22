# frozen_string_literal: true

require "digest"
require "json"
require_relative "version"

module PostPdf
  # Stable content digest for incremental rebuild decisions.
  module Fingerprint
    module_function

    def file_sha256(path)
      Digest::SHA256.file(path).hexdigest
    end

    def string_sha256(str)
      Digest::SHA256.hexdigest(str.to_s)
    end

    # Recursively sort hash keys so equivalent structures hash identically.
    def canonicalize(obj)
      case obj
      when Hash
        obj.keys.map(&:to_s).sort.each_with_object({}) do |k, out|
          val = obj.key?(k) ? obj[k] : obj[k.to_sym]
          out[k] = canonicalize(val)
        end
      when Array
        obj.map { |v| canonicalize(v) }
      else
        obj
      end
    end

    # Inputs that affect the rendered PDF (not just the source).
    def document_digest(parts)
      payload = {
        "template_version" => TEMPLATE_VERSION,
        "parts" => canonicalize(parts)
      }
      string_sha256(JSON.generate(payload))
    end
  end
end
