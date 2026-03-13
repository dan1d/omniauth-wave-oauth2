# frozen_string_literal: true

require 'spec_helper'

RSpec.describe OmniAuth::Strategies::WaveOauth2 do
  let(:app) { ->(_env) { [200, {}, ['OK']] } }
  let(:strategy) { described_class.new(app, 'test_client_id', 'test_client_secret') }

  describe 'configuration' do
    it 'has correct name' do
      expect(strategy.options.name).to eq('wave_oauth2')
    end

    it 'uses correct site' do
      expect(strategy.options.client_options.site).to eq('https://api.waveapps.com')
    end

    it 'uses correct authorize URL' do
      expect(strategy.options.client_options.authorize_url).to eq('/oauth2/authorize/')
    end

    it 'uses correct token URL' do
      expect(strategy.options.client_options.token_url).to eq('/oauth2/token/')
    end

    it 'uses request_body auth scheme' do
      expect(strategy.options.client_options.auth_scheme).to eq(:request_body)
    end

    it 'requests correct scopes' do
      expect(strategy.options.authorize_params.scope).to eq('account:read business:read user:read')
    end
  end

  describe 'info' do
    let(:raw_info) do
      {
        'user_id' => 'user-123',
        'email' => 'test@example.com',
        'first_name' => 'Jane',
        'last_name' => 'Doe',
        'name' => 'Jane Doe',
        'business_id' => 'biz-456',
        'business_name' => "Jane's Bakery"
      }
    end

    before do
      allow(strategy).to receive(:raw_info).and_return(raw_info)
    end

    it 'returns email' do
      expect(strategy.info[:email]).to eq('test@example.com')
    end

    it 'returns name' do
      expect(strategy.info[:name]).to eq('Jane Doe')
    end

    it 'returns first_name' do
      expect(strategy.info[:first_name]).to eq('Jane')
    end

    it 'returns last_name' do
      expect(strategy.info[:last_name]).to eq('Doe')
    end

    it 'returns business_name' do
      expect(strategy.info[:business_name]).to eq("Jane's Bakery")
    end
  end

  describe 'uid' do
    context 'when business_id is present' do
      before do
        allow(strategy).to receive(:raw_info).and_return(
          'business_id' => 'biz-456',
          'user_id' => 'user-123'
        )
      end

      it 'returns business_id' do
        expect(strategy.uid).to eq('biz-456')
      end
    end

    context 'when business_id is nil' do
      before do
        allow(strategy).to receive(:raw_info).and_return(
          'business_id' => nil,
          'user_id' => 'user-123'
        )
      end

      it 'falls back to user_id' do
        expect(strategy.uid).to eq('user-123')
      end
    end
  end

  describe '#build_access_token' do
    let(:access_token) { instance_double(OAuth2::AccessToken) }
    let(:oauth_client) { instance_double(OAuth2::Client) }
    let(:auth_code) { instance_double(OAuth2::Strategy::AuthCode) }
    let(:rack_env) do
      {
        'rack.input' => StringIO.new,
        'REQUEST_METHOD' => 'GET',
        'PATH_INFO' => '/auth/wave_oauth2/callback',
        'QUERY_STRING' => 'code=test_code&state=test_state',
        'HTTP_HOST' => 'example.com'
      }
    end

    before do
      allow(oauth_client).to receive_messages(site: 'https://api.waveapps.com', auth_code: auth_code)
      allow(auth_code).to receive(:get_token).and_return(access_token)
      allow(strategy).to receive_messages(client: oauth_client,
                                          callback_url: 'https://example.com/auth/wave_oauth2/callback?code=test_code', request: Rack::Request.new(rack_env), token_params: OmniAuth::Strategy::Options.new({}), deep_symbolize: {})
    end

    it 'strips query params from callback_url for redirect_uri' do
      strategy.build_access_token

      expect(auth_code).to have_received(:get_token).with(
        'test_code',
        hash_including(redirect_uri: 'https://example.com/auth/wave_oauth2/callback'),
        anything
      )
    end

    context 'when token exchange fails' do
      before do
        error_response = double('response', status: 400, body: 'Bad Request', headers: {}, parsed: {})
        allow(auth_code).to receive(:get_token).and_raise(OAuth2::Error.new(error_response))
      end

      it 're-raises the OAuth2 error' do
        expect { strategy.build_access_token }.to raise_error(OAuth2::Error)
      end
    end
  end

  describe 'extra' do
    let(:raw_info) { { 'user_id' => 'user-123' } }

    before do
      allow(strategy).to receive(:raw_info).and_return(raw_info)
    end

    it 'includes raw_info' do
      expect(strategy.extra[:raw_info]).to eq(raw_info)
    end
  end

  describe '#raw_info' do
    let(:access_token) { instance_double(OAuth2::AccessToken) }
    let(:graphql_response) do
      instance_double(OAuth2::Response, body: {
        'data' => {
          'user' => {
            'id' => 'user-abc',
            'firstName' => 'Jane',
            'lastName' => 'Doe',
            'defaultEmail' => 'jane@example.com'
          },
          'businesses' => {
            'edges' => [
              {
                'node' => {
                  'id' => 'QnVzaW5lc3M6abc123',
                  'name' => "Jane's Bakery"
                }
              }
            ]
          }
        }
      }.to_json)
    end

    before do
      allow(strategy).to receive(:access_token).and_return(access_token)
      allow(access_token).to receive(:post).and_return(graphql_response)
    end

    it 'fetches user and business info via GraphQL' do
      info = strategy.raw_info

      expect(info['user_id']).to eq('user-abc')
      expect(info['email']).to eq('jane@example.com')
      expect(info['first_name']).to eq('Jane')
      expect(info['last_name']).to eq('Doe')
      expect(info['name']).to eq('Jane Doe')
      expect(info['business_id']).to eq('QnVzaW5lc3M6abc123')
      expect(info['business_name']).to eq("Jane's Bakery")
    end

    it 'posts to the Wave GraphQL endpoint' do
      strategy.raw_info

      expect(access_token).to have_received(:post).with(
        'https://gql.waveapps.com/graphql/public',
        hash_including(
          headers: { 'Content-Type' => 'application/json' }
        )
      )
    end

    context 'when GraphQL request fails' do
      before do
        allow(access_token).to receive(:post).and_raise(StandardError.new('connection refused'))
      end

      it 'returns fallback hash with nil user_id' do
        expect(strategy.raw_info).to eq('user_id' => nil)
      end
    end

    context 'when response has no data' do
      let(:graphql_response) do
        instance_double(OAuth2::Response, body: { 'data' => nil }.to_json)
      end

      it 'returns hash with nil values' do
        info = strategy.raw_info

        expect(info['user_id']).to be_nil
        expect(info['business_id']).to be_nil
        expect(info['name']).to eq('')
      end
    end

    context 'when user has no businesses' do
      let(:graphql_response) do
        instance_double(OAuth2::Response, body: {
          'data' => {
            'user' => {
              'id' => 'user-abc',
              'firstName' => 'Jane',
              'lastName' => nil,
              'defaultEmail' => 'jane@example.com'
            },
            'businesses' => { 'edges' => [] }
          }
        }.to_json)
      end

      it 'returns nil business fields and handles nil lastName' do
        info = strategy.raw_info

        expect(info['business_id']).to be_nil
        expect(info['business_name']).to be_nil
        expect(info['name']).to eq('Jane')
      end
    end
  end
end
