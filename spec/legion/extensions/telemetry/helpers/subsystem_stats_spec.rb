# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'legion/data'
model_bootstrap_database = Sequel.sqlite
Sequel::Model.db = model_bootstrap_database
model_bootstrap_database.create_table(:llm_message_inference_requests) do
  primary_key :id
  String :operation
  DateTime :inserted_at
end
model_bootstrap_database.create_table(:llm_message_inference_responses) do
  primary_key :id
  foreign_key :message_inference_request_id, :llm_message_inference_requests
  String :provider_instance
  DateTime :inserted_at
end
model_bootstrap_database.create_table(:llm_message_inference_metrics) do
  primary_key :id
  foreign_key :message_inference_request_id, :llm_message_inference_requests
  foreign_key :message_inference_response_id, :llm_message_inference_responses
  Integer :input_tokens
  Integer :output_tokens
  Integer :total_tokens
  Float :cost_usd
  Integer :latency_ms
  DateTime :inserted_at
end
Legion::Data::Connection.sequel = model_bootstrap_database
require 'legion/data/models/llm/message_inference_request'
require 'legion/data/models/llm/message_inference_response'
require 'legion/data/models/llm/message_inference_metric'
require 'legion/extensions/llm/ledger/runners/usage_reporter'
require 'legion/gaia'
require 'legion/extensions/telemetry/helpers/subsystem_stats'

at_exit { model_bootstrap_database.disconnect }

RSpec.describe Legion::Extensions::Telemetry::Helpers::SubsystemStats do
  let(:collector) { described_class }

  describe '.collect_transport' do
    context 'when Legion::Transport is not defined' do
      it 'returns nil' do
        hide_const('Legion::Transport')
        expect(collector.collect_transport).to be_nil
      end
    end

    context 'when Legion::Transport is defined' do
      it 'returns a hash or nil' do
        result = collector.collect_transport
        expect(result).to(satisfy { |r| r.nil? || r.is_a?(Hash) })
      end
    end
  end

  describe '.collect_cache' do
    context 'when Legion::Cache is not defined' do
      it 'returns nil' do
        hide_const('Legion::Cache')
        expect(collector.collect_cache).to be_nil
      end
    end

    context 'when Legion::Cache is defined' do
      it 'returns a hash or nil' do
        result = collector.collect_cache
        expect(result).to(satisfy { |r| r.nil? || r.is_a?(Hash) })
      end
    end
  end

  describe '.collect_data' do
    context 'when Legion::Data is not defined' do
      it 'returns nil' do
        hide_const('Legion::Data')
        expect(collector.collect_data).to be_nil
      end
    end

    it 'reports changing live Sequel pool size and disconnects the disposable database' do
      database = Sequel.sqlite(max_connections: 2)
      allow(Legion::Data).to receive(:connected?).and_return(true)
      allow(Legion::Data).to receive(:connection).and_return(database)
      database.disconnect

      idle = collector.collect_data
      database.synchronize do
        active = collector.collect_data
        expect(active[:pool_size]).to be > idle[:pool_size]
      end
    ensure
      database&.disconnect
    end

    it 'reports sanitized structured failures through the logging helper' do
      allow(Legion::Data).to receive(:connection).and_raise(StandardError, 'password=secret')
      failures = []
      allow(collector).to receive(:handle_exception) { |exception, **options| failures << [exception, options] }

      expect(collector.collect_data).to be_nil
      expect(failures.first.first.message).to eq('telemetry data collection failed (StandardError)')
      expect(failures.first.first.message).not_to include('password=secret')
      expect(failures.first.last).to include(level: :warn, handled: true, operation: 'telemetry.collect_data')
    end
  end

  describe '.collect_llm' do
    it 'reports changing recent ledger aggregates and excludes old records' do
      database = Sequel.sqlite
      models = [
        Legion::Data::Models::LLM::MessageInferenceRequest,
        Legion::Data::Models::LLM::MessageInferenceResponse,
        Legion::Data::Models::LLM::MessageInferenceMetric
      ]
      previous_connection = Legion::Data::Connection.sequel
      database.create_table(:llm_message_inference_requests) do
        primary_key :id
        String :operation
        DateTime :inserted_at
      end
      database.create_table(:llm_message_inference_responses) do
        primary_key :id
        foreign_key :message_inference_request_id, :llm_message_inference_requests
        String :provider_instance
        DateTime :inserted_at
      end
      database.create_table(:llm_message_inference_metrics) do
        primary_key :id
        foreign_key :message_inference_request_id, :llm_message_inference_requests
        foreign_key :message_inference_response_id, :llm_message_inference_responses
        Integer :input_tokens
        Integer :output_tokens
        Integer :total_tokens
        Float :cost_usd
        Integer :latency_ms
        DateTime :inserted_at
      end
      Legion::Data::Connection.sequel = database
      previous_datasets = models.to_h { |model| [model, model.dataset] }
      models.each { |model| model.dataset = database[model.table_name] }
      allow(Legion::Data).to receive(:connected?).and_return(true)
      failures = []
      allow(collector).to receive(:handle_exception) { |exception, **options| failures << [exception, options] }

      insert_metric = lambda do |recorded_at:, input_tokens:, output_tokens:, total_tokens:, cost_usd:|
        request_id = database[:llm_message_inference_requests].insert(operation: 'chat', inserted_at: recorded_at)
        response_id = database[:llm_message_inference_responses].insert(
          message_inference_request_id: request_id, provider_instance: 'local', inserted_at: recorded_at
        )
        database[:llm_message_inference_metrics].insert(
          message_inference_request_id: request_id, message_inference_response_id: response_id,
          input_tokens: input_tokens, output_tokens: output_tokens, total_tokens: total_tokens,
          cost_usd: cost_usd, latency_ms: 125, inserted_at: recorded_at
        )
      end

      now = Time.now.utc
      insert_metric.call(recorded_at: now - 7200, input_tokens: 900, output_tokens: 900, total_tokens: 1800, cost_usd: 9.0)
      insert_metric.call(recorded_at: now - 900, input_tokens: 30, output_tokens: 12, total_tokens: 42, cost_usd: 0.25)

      first = collector.collect_llm
      expect(failures).to be_empty
      expect(first).to include(
        source: :llm_ledger, scope: :shared_ledger, record_count: 1,
        total_input_tokens: 30, total_output_tokens: 12, total_tokens: 42
      )

      insert_metric.call(recorded_at: Time.now.utc - 600, input_tokens: 20, output_tokens: 8, total_tokens: 28, cost_usd: 0.15)
      second = collector.collect_llm
      expect(second).to include(record_count: 2, total_input_tokens: 50, total_output_tokens: 20, total_tokens: 70)
    ensure
      models&.each { |model| model.dataset = previous_datasets[model] }
      Legion::Data::Connection.sequel = previous_connection
      database&.disconnect
    end

    it 'quietly returns nil when the optional ledger owner is unavailable' do
      hide_const('Legion::Extensions::Llm::Ledger::Runners::UsageReporter')
      expect(collector).not_to receive(:handle_exception)

      expect(collector.collect_llm).to be_nil
    end
  end

  describe '.collect_extensions' do
    context 'when Legion::Extensions is defined' do
      it 'returns a hash or nil' do
        result = collector.collect_extensions
        expect(result).to(satisfy { |r| r.nil? || r.is_a?(Hash) })
      end
    end
  end

  describe '.collect_gaia' do
    context 'when Legion::Gaia is not defined' do
      it 'returns nil' do
        hide_const('Legion::Gaia')
        expect(collector.collect_gaia).to be_nil
      end
    end

    it 'reports the real Gaia status tick mode, not a phase' do
      registry = Legion::Gaia::Registry.instance
      tick_host = Struct.new(:last_tick_result).new({ mode: :active })
      allow(registry).to receive(:tick_host).and_return(tick_host)
      original = {
        started:       Legion::Gaia.instance_variable_get(:@started),
        mode:          Legion::Gaia.instance_variable_get(:@mode),
        tick_count:    Legion::Gaia.instance_variable_get(:@tick_count),
        started_at:    Legion::Gaia.instance_variable_get(:@started_at),
        registry:      Legion::Gaia.instance_variable_get(:@registry),
        router_bridge: Legion::Gaia.instance_variable_get(:@router_bridge)
      }
      Legion::Gaia.instance_variable_set(:@started, true)
      Legion::Gaia.instance_variable_set(:@mode, :router)
      Legion::Gaia.instance_variable_set(:@tick_count, 7)
      Legion::Gaia.instance_variable_set(:@started_at, Time.now.utc)
      Legion::Gaia.instance_variable_set(:@registry, registry)
      Legion::Gaia.instance_variable_set(:@router_bridge, nil)

      expect(collector.collect_gaia).to eq(started: true, tick_count: 7, tick_mode: 'active')
    ensure
      original&.each { |name, value| Legion::Gaia.instance_variable_set(:"@#{name}", value) }
    end
  end
end
