module Bench
  # P0: the filler routes answer as Amber's do (200, text/plain, "unused").
  class FillerController < ApplicationController
    def show
      render plain: "unused", content_type: "text/plain"
      response.charset = false # after render, which sets the default charset
    end
  end
end
