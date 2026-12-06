import re

from django.conf import settings
from django.conf.urls.static import static
from django.contrib import admin
from django.http import JsonResponse
from django.urls import include, path
from django.views.generic import TemplateView


def openapi_schema(request):
    """Expose a lightweight OpenAPI document for the function-based API."""
    from rentals.urls import urlpatterns as api_urlpatterns

    paths = {}
    for route in api_urlpatterns:
        view = route.callback
        methods = getattr(view, "allowed_methods", ("GET",))
        methods = [method.lower() for method in methods if method not in {"OPTIONS", "HEAD"}]
        url_path = "/api/" + str(route.pattern)
        url_path = re.sub(r"<(?:int|str|slug|uuid):([^>]+)>", r"{\1}", url_path)
        operations = {}
        for method in methods:
            operations[method] = {
                "operationId": route.name or view.__name__,
                "summary": (route.name or view.__name__).replace("_", " ").capitalize(),
                "responses": {"200": {"description": "JSON response"}},
            }
        paths[url_path] = operations

    return JsonResponse({
        "openapi": "3.0.3",
        "info": {"title": "Property24 API", "version": "1.0.0"},
        "servers": [{"url": "/"}],
        "components": {"securitySchemes": {"BearerAuth": {
            "type": "http", "scheme": "bearer", "bearerFormat": "JWT"
        }}},
        "paths": paths,
    })


urlpatterns = [
    path("api/schema/", openapi_schema, name="openapi_schema"),
    path("swagger/", TemplateView.as_view(
        template_name="swagger_ui.html",
        extra_context={"schema_url": "/api/schema/"},
    ), name="swagger_ui"),
    path("admin/", admin.site.urls),
    path("api/", include("rentals.urls")),
]

if settings.DEBUG:
    urlpatterns += static(settings.MEDIA_URL, document_root=settings.MEDIA_ROOT)
