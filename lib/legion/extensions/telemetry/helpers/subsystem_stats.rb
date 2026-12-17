# frozen_string_literal: true

require 'legion/logging/helper'

module Legion
  module Extensions
    module Telemetry
      module Helpers
        module SubsystemStats
          extend Legion::Logging::Helper

          module_function

          def collect_transport
            return nil unless Legion.const_defined?(:Transport, false)

            stats = {}

            if Legion::Transport.respond_to?(:connection) && Legion::Transport.connection.respond_to?(:status)
              stats[:connection_status] = Legion::Transport.connection.status.to_s
            end

            if Legion::Transport.respond_to?(:connection) && Legion::Transport.connection.respond_to?(:channel_max)
              stats[:channel_max] = Legion::Transport.connection.channel_max
            end

            stats
          rescue StandardError => e
            report_collection_failure(subsystem: :transport, exception: e)
            nil
          end

          def collect_cache
            return nil unless defined?(Legion::Cache)

            stats = {}

            if Legion::Cache.respond_to?(:stats)
              raw = Legion::Cache.stats
              stats.merge!(raw) if raw.is_a?(Hash)
            end

            stats
          rescue StandardError => e
            report_collection_failure(subsystem: :cache, exception: e)
            nil
          end

          def collect_data
            return nil unless defined?(Legion::Data)

            stats = {}

            stats[:connected] = Legion::Data.connected? if Legion::Data.respond_to?(:connected?)

            connection = Legion::Data.connection if Legion::Data.respond_to?(:connection)
            pool = connection.pool if connection.respond_to?(:pool)
            stats[:pool_size] = pool.size if pool.respond_to?(:size)
            stats
          rescue StandardError => e
            report_collection_failure(subsystem: :data, exception: e)
            nil
          end

          def collect_llm
            return nil unless defined?(Legion::Extensions::Llm::Ledger::Runners::UsageReporter)
            return nil unless Legion::Extensions::Llm::Ledger::Runners::UsageReporter.respond_to?(:summary)
            return nil unless defined?(Legion::Data::Models::LLM::MessageInferenceMetric)
            return nil unless Legion::Data.respond_to?(:connected?) && Legion::Data.connected?

            window_end = Time.now.utc
            window_start = window_end - 3600
            row = Legion::Extensions::Llm::Ledger::Runners::UsageReporter.summary(since: window_start, until_: window_end).first
            return nil unless row

            {
              source:              :llm_ledger,
              scope:               :shared_ledger,
              window_start:        window_start.to_i,
              window_end:          window_end.to_i,
              record_count:        row[:request_count],
              total_input_tokens:  row[:total_input_tokens],
              total_output_tokens: row[:total_output_tokens],
              total_tokens:        row[:grand_total_tokens],
              total_cost_usd:      row[:total_cost_usd],
              avg_latency_ms:      row[:avg_latency_ms]
            }.compact
          rescue StandardError => e
            report_collection_failure(subsystem: :llm, exception: e)
            nil
          end

          def collect_extensions
            return nil unless defined?(Legion::Extensions)

            stats = {}

            if Legion::Extensions.respond_to?(:loaded)
              loaded = Legion::Extensions.loaded
              stats[:loaded_count] = loaded.is_a?(Array) ? loaded.length : loaded.to_i
            end

            stats
          rescue StandardError => e
            report_collection_failure(subsystem: :extensions, exception: e)
            nil
          end

          def collect_gaia
            return nil unless defined?(Legion::Gaia)

            return nil unless Legion::Gaia.respond_to?(:status)

            status = Legion::Gaia.status
            return nil unless status.is_a?(Hash)

            stats = status.slice(:started, :tick_count, :tick_mode).compact
            stats[:tick_mode] = stats[:tick_mode].to_s if stats.key?(:tick_mode)
            stats
          rescue StandardError => e
            report_collection_failure(subsystem: :gaia, exception: e)
            nil
          end

          def report_collection_failure(subsystem:, exception:)
            sanitized = StandardError.new("telemetry #{subsystem} collection failed (#{exception.class})")
            sanitized.set_backtrace(exception.backtrace)
            handle_exception(sanitized, level: :warn, handled: true, operation: "telemetry.collect_#{subsystem}")
          end
        end
      end
    end
  end
end
