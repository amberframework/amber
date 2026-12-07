class RedirectController < Amber::Controller::Base
  def index
    "Index"
  end

  def show
    "Show"
  end

  def edit
    "Edit"
  end

  def update
    "Update"
  end

  def destroy
    "Destroy"
  end
end

class HelloController < Amber::Controller::Base
  @total : Int32 = 0

  before_action do
    only [:index, :world, :show] { increment(3) }
    only :index { increment(1) }
    all { say_hello }
    except :index { increment(2) }
  end

  after_action do
    only [:index, :world] { increment(2) }
    except [:index, :world] { increment(1) }
  end

  def index
    "Index"
  end

  def show
    "Show"
  end

  def new
    "New"
  end

  def edit
    "Edit"
  end

  def update
    "Update"
  end

  def create
    "Create"
  end

  def destroy
    "Destroy"
  end

  def world
    "Hello World!"
  end

  def say_hello
    "Hello Amber!"
  end

  def client_ip_address
    client_ip.not_nil!.address
  end

  def increment(n)
    @total = @total + n
  end

  def total
    @total
  end
end

class RenderController < Amber::Controller::Base
  def render_template_page
    render(path: "spec/support/sample/views", template: "test/test.ecr", layout: false)
  end

  def render_template_from_windows_controller_path
    render(
      path: "spec/support/sample/views",
      template: "test.ecr",
      layout: false,
      folder: "C:\\app\\src\\controllers\\test_controller.cr"
    )
  end

  def render_partial
    render(path: "spec/support/sample/views", partial: "test/_test.ecr")
  end

  def render_with_layout
    render("test/test.ecr", layout: "layout.ecr", path: "spec/support/sample/views", folder: "./")
  end

  def render_multiple_partials_in_layout
    render("test/test.ecr", layout: "layout_with_partials.ecr", path: "spec/support/sample/views", folder: "./")
  end

  def render_with_csrf
    render(path: "spec/support/sample/views", partial: "test/_form.ecr")
  end

  def render_with_flash
    flash["error"] = "Displays error Message!"
    render(path: "spec/support/sample/views", template: "test/flash.ecr", layout: false)
  end
end

class RenderLayoutFalseController < Amber::Controller::Base
  LAYOUT = false

  def render_with_layout
    render("test/test.ecr", layout: "layout.ecr", path: "spec/support/sample/views", folder: "./")
  end
end

class ResponsesController < Amber::Controller::Base
  def index
    respond_with do
      html "<html><body><h1>Elorest <3 Amber</h1></body></html>"
      json type: "json", name: "Amberator"
      xml "<xml><body><h1>Sort of xml</h1></body></xml>"
      text "Hello I'm text!"
      js "console.log('Everyone <3 Amber')"
    end
  end

  def show
    respond_with do
      html "<html><body><h1>Elorest <3 Amber</h1></body></html>"
      json type: "json", name: "Amberator"
    end
  end

  def html_only
    respond_with do
      html "<h1>Amber</h1>"
    end
  end

  def markdown_response
    respond_with do
      html { "<h1>Amber</h1>" }
      markdown "# Amber\n"
    end
  end

  def custom_status_code
    respond_with(403) do
      json type: "json", error: "Unauthorized"
    end
  end

  def block_html
    respond_with do
      html do
        "<html><body><h1>Elorest <3 Amber</h1></body></html>"
      end
      json type: "json", name: "Amberator"
    end
  end

  def block_redirect
    respond_with do
      html do
        redirect_to "/some_path"
      end
      json type: "json", name: "Amberator"
    end
  end

  def block_redirect_flash
    respond_with do
      html do
        redirect_to "/some_path", flash: {"success" => "amber is the bizness"}
      end
      json type: "json", name: "Amberator"
    end
  end

  def block_perm_redirect
    respond_with do
      html do
        redirect_to "/some_path", status: 301
      end
      json type: "json", name: "Amberator"
    end
  end

  def proc_html
    respond_with do
      html -> { "<html><body><h1>Elorest <3 Amber</h1></body></html>" }
      json type: "json", name: "Amberator"
    end
  end

  def proc_redirect
    respond_with do
      html -> { redirect_to "/some_path" }
      json type: "json", name: "Amberator"
    end
  end

  def proc_redirect_flash
    respond_with do
      html -> { redirect_to "/some_path", flash: {"success" => "amber is the bizness"} }
      json type: "json", name: "Amberator"
    end
  end

  def proc_perm_redirect
    respond_with do
      html -> { redirect_to "/some_path", status: 301 }
      json type: "json", name: "Amberator"
    end
  end
end
