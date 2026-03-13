# frozen_string_literal: true

require 'omniauth-oauth2'
require 'faraday'
require 'json'

module OmniAuth
  module Strategies
    # OmniAuth strategy for Wave (by H&R Block) OAuth2.
    #
    # Wave uses standard OAuth2 with ~2-hour access tokens and refresh tokens.
    # The authorize and token endpoints are on api.waveapps.com.
    # API data is fetched via GraphQL at gql.waveapps.com/graphql/public.
    #
    # Note: Requires Wave Pro Plan ($19/mo) for third-party API access.
    #
    # @example Basic usage
    #   provider :wave_oauth2, ENV['WAVE_CLIENT_ID'], ENV['WAVE_CLIENT_SECRET']
    #
    # @example With Devise
    #   config.omniauth :wave_oauth2, ENV['WAVE_CLIENT_ID'], ENV['WAVE_CLIENT_SECRET']
    #
    class WaveOauth2 < OmniAuth::Strategies::OAuth2
      option :name, 'wave_oauth2'

      option :client_options, {
        site: 'https://api.waveapps.com',
        authorize_url: '/oauth2/authorize/',
        token_url: '/oauth2/token/',
        auth_scheme: :request_body
      }

      option :authorize_params, {
        scope: 'account:read business:read user:read'
      }

      # UID is the Wave business ID (primary identifier for the connected account)
      uid { raw_info['business_id'] || raw_info['user_id'] }

      info do
        {
          email: raw_info['email'],
          name: raw_info['name'],
          first_name: raw_info['first_name'],
          last_name: raw_info['last_name'],
          business_name: raw_info['business_name']
        }
      end

      extra do
        { raw_info: raw_info }
      end

      def raw_info
        @raw_info ||= fetch_user_and_business_info
      end

      # Override to strip query params from callback_url for redirect_uri matching.
      # Wave requires the redirect_uri to match exactly.
      def build_access_token
        redirect_uri = callback_url.sub(/\?.*/, '')
        log(:info, "Token exchange — site: #{client.site}, redirect_uri: #{redirect_uri}")
        verifier = request.params['code']
        client.auth_code.get_token(
          verifier,
          { redirect_uri: redirect_uri }.merge(token_params.to_hash(symbolize_keys: true)),
          deep_symbolize(options.auth_token_params)
        )
      rescue ::OAuth2::Error => e
        log(:error, "Token exchange FAILED: status=#{e.response&.status} body=#{e.response&.body}")
        raise
      end

      private

      GRAPHQL_URL = 'https://gql.waveapps.com/graphql/public'

      USER_QUERY = <<~GRAPHQL
        query {
          user {
            id
            firstName
            lastName
            defaultEmail
          }
          businesses(page: 1, pageSize: 1) {
            edges {
              node {
                id
                name
              }
            }
          }
        }
      GRAPHQL

      def fetch_user_and_business_info
        response = access_token.post(GRAPHQL_URL, {
                                       body: { query: USER_QUERY }.to_json,
                                       headers: { 'Content-Type' => 'application/json' }
                                     })

        data = JSON.parse(response.body)['data'] || {}
        user = data['user'] || {}
        business = data.dig('businesses', 'edges', 0, 'node') || {}

        {
          'user_id' => user['id'],
          'email' => user['defaultEmail'],
          'first_name' => user['firstName'],
          'last_name' => user['lastName'],
          'name' => [user['firstName'], user['lastName']].compact.join(' '),
          'business_id' => business['id'],
          'business_name' => business['name']
        }
      rescue StandardError => e
        log(:warn, "Failed to fetch user/business info: #{e.message}")
        { 'user_id' => nil }
      end

      def log(level, message)
        return unless defined?(OmniAuth.logger) && OmniAuth.logger

        OmniAuth.logger.send(level, "[WaveOauth2] #{message}")
      end
    end
  end
end
